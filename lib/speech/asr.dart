import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

/// 离线语音转文字（sherpa-onnx 流式中文模型，随包约 80 MB，不联网）。
/// 识别放在后台 isolate 里跑，界面不卡。对外只有 [start] / [stop]。
///
/// [onText] 的 isFinal=false 是正在说的这一句（会不断变化），
/// isFinal=true 是一句说完了（停顿约 1 秒），之后从空开始下一句。
class Asr {
  Asr._();
  static final instance = Asr._();

  static const _files = ['encoder.int8.onnx', 'decoder.int8.onnx', 'joiner.int8.onnx', 'tokens.txt'];

  final _rec = AudioRecorder();
  SendPort? _to;
  ReceivePort? _from;
  StreamSubscription<Uint8List>? _mic;
  void Function(String text, bool isFinal)? _onText;
  Completer<void>? _flushed;
  Timer? _idle;

  bool get listening => _mic != null;

  /// 没给麦克风权限时返回 false。
  Future<bool> start(void Function(String text, bool isFinal) onText) async {
    if (listening) return true;
    if (!await _rec.hasPermission()) return false;
    _idle?.cancel();
    _onText = onText;
    await _ensureWorker();
    final pcm = await _rec.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
        noiseSuppress: true,
        autoGain: true,
      ),
    );
    _mic = pcm.listen((b) => _to?.send(TransferableTypedData.fromList([b])));
    return true;
  }

  /// 停下：把最后半句也识别完再回调一次 isFinal=true。
  Future<void> stop() async {
    final m = _mic;
    if (m == null) return;
    _mic = null;
    await _rec.stop();
    await m.cancel();
    _flushed = Completer();
    _to?.send('flush');
    await _flushed!.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    _onText = null;
    // 两分钟不用就把模型从内存里放掉
    _idle = Timer(const Duration(minutes: 2), _kill);
  }

  void _kill() {
    _to?.send('close');
    _from?.close();
    _to = null;
    _from = null;
  }

  Future<void> _ensureWorker() async {
    if (_to != null) return;
    final dir = await _unpack();
    final from = ReceivePort();
    _from = from;
    final ready = Completer<SendPort>();
    from.listen((msg) {
      if (msg is SendPort) {
        ready.complete(msg);
      } else if (msg is List && msg.length == 2) {
        if (msg[0] == 'flushed') {
          final s = msg[1] as String;
          if (s.isNotEmpty) _onText?.call(s, true);
          _flushed?.complete();
        } else {
          _onText?.call(msg[1] as String, msg[0] == 'final');
        }
      } else if (msg is String && !ready.isCompleted) {
        ready.completeError(Exception(msg));
      }
    });
    await Isolate.spawn(_worker, [from.sendPort, dir]);
    _to = await ready.future;
  }

  /// 模型要以文件路径加载：第一次用时从安装包里拷出来。
  static Future<String> _unpack() async {
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/asr');
    await dir.create(recursive: true);
    for (final n in _files) {
      final f = File('${dir.path}/$n');
      final data = await rootBundle.load('assets/asr/$n');
      if (await f.exists() && await f.length() == data.lengthInBytes) continue;
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      await tmp.rename(f.path);
    }
    return dir.path;
  }
}

void _worker(List args) {
  final out = args[0] as SendPort;
  final dir = args[1] as String;
  final so.OnlineRecognizer rec;
  try {
    so.initBindings();
    rec = so.OnlineRecognizer(
      so.OnlineRecognizerConfig(
        model: so.OnlineModelConfig(
          transducer: so.OnlineTransducerModelConfig(
            encoder: '$dir/encoder.int8.onnx',
            decoder: '$dir/decoder.int8.onnx',
            joiner: '$dir/joiner.int8.onnx',
          ),
          tokens: '$dir/tokens.txt',
          numThreads: 2,
          debug: false,
        ),
        rule1MinTrailingSilence: 2.0,
        rule2MinTrailingSilence: 0.9,
      ),
    );
  } catch (e) {
    out.send('$e');
    return;
  }
  var stream = rec.createStream();
  var last = '';
  final inbox = ReceivePort();
  out.send(inbox.sendPort);

  String decode() {
    while (rec.isReady(stream)) {
      rec.decode(stream);
    }
    return rec.getResult(stream).text.trim();
  }

  inbox.listen((msg) {
    if (msg is TransferableTypedData) {
      final b = msg.materialize().asUint8List();
      final pcm = b.buffer.asByteData(b.offsetInBytes, b.lengthInBytes);
      final n = b.lengthInBytes ~/ 2;
      final f = Float32List(n);
      for (var i = 0; i < n; i++) {
        f[i] = pcm.getInt16(i * 2, Endian.little) / 32768.0;
      }
      stream.acceptWaveform(samples: f, sampleRate: 16000);
      final text = decode();
      if (rec.isEndpoint(stream)) {
        if (text.isNotEmpty) out.send(['final', text]);
        rec.reset(stream);
        last = '';
      } else if (text != last) {
        last = text;
        out.send(['partial', text]);
      }
    } else if (msg == 'flush') {
      // 补一小段静音，把最后几个字推出来
      stream.acceptWaveform(samples: Float32List(16000 * 6 ~/ 10), sampleRate: 16000);
      final text = decode();
      out.send(['flushed', text]);
      stream.free();
      stream = rec.createStream();
      last = '';
    } else if (msg == 'close') {
      stream.free();
      rec.free();
      inbox.close();
    }
  });
}
