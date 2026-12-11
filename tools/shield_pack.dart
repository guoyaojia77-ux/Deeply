import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const defaultCertHex = '0000000000000000000000000000000000000000000000000000000000000000';
const expectedPackage = 'app.pockettavern.pocket_tavern';
const subkeyDomain = 'deeply-dpk-v1';

const _dpkMagic = <int>[0x44, 0x50, 0x4B, 0x31]; // DPK1
const kindCore = 1;
const kindFox = 2;

void main(List<String> args) {
  var certHex = defaultCertHex;
  var keepSalt = false;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--cert' && i + 1 < args.length) {
      certHex = args[++i];
    } else if (args[i] == '--keep-salt') {
      keepSalt = true;
    }
  }

  final cert32 = hexToBytes(certHex);
  if (cert32.length != 32) {
    stderr.writeln('Expected 32-byte SHA-256 hex cert, got ${cert32.length} bytes.');
    exit(1);
  }

  final root = Directory.current;
  final sourcesFile = File('${root.path}/tools/vault_sources.json');
  final foxDir = Directory('${root.path}/assets/pets/fox');
  final vaultDir = Directory('${root.path}/assets/vault');
  final headerFile = File('${root.path}/android/app/src/main/cpp/shield_salt.h');

  if (!sourcesFile.existsSync()) {
    stderr.writeln('Missing ${sourcesFile.path}');
    exit(1);
  }
  if (!foxDir.existsSync()) {
    stderr.writeln('Missing ${foxDir.path}');
    exit(1);
  }

  final rng = Random.secure();
  final salt32 = (keepSalt ? _tryReadExistingSalt(headerFile) : null) ?? _randomBytes(rng, 32);

  final pkgBytes = Uint8List.fromList(utf8.encode(expectedPackage));
  final kMaster = sha256Bytes(_concat([cert32, cert32, pkgBytes, salt32, Uint8List.fromList([0])]));

  // Pack core.dpk
  final rawSourcesText = sourcesFile.readAsStringSync();
  final decoded = jsonDecode(rawSourcesText) as Map<String, dynamic>;
  final corePlain = Uint8List.fromList(utf8.encode(jsonEncode(decoded)));
  final coreSubKey = deriveSubKey(kMaster, kindCore);
  final coreDpk = sealDpk(kindCore, corePlain, coreSubKey, _randomBytes(rng, 12));

  // Pack fox.dpk
  final foxFiles = foxDir.listSync().whereType<File>().toList()
    ..sort((a, b) => _baseName(a.path).compareTo(_baseName(b.path)));
  final foxArchive = _buildBinaryArchive(foxFiles);
  final foxSubKey = deriveSubKey(kMaster, kindFox);
  final foxDpk = sealDpk(kindFox, foxArchive, foxSubKey, _randomBytes(rng, 12));

  vaultDir.createSync(recursive: true);
  File('${vaultDir.path}/core.dpk').writeAsBytesSync(coreDpk, flush: true);
  File('${vaultDir.path}/fox.dpk').writeAsBytesSync(foxDpk, flush: true);

  headerFile.parent.createSync(recursive: true);
  headerFile.writeAsStringSync(_generateShieldSaltHeader(rng, salt32), flush: true);

  stdout.writeln(
    'Packed vault: core.dpk (${coreDpk.length} B), fox.dpk (${foxDpk.length} B), '
    'generated ${headerFile.path}',
  );
}

Uint8List deriveSubKey(Uint8List master32, int kind) {
  return sha256Bytes(
    _concat([
      master32,
      Uint8List.fromList([kind & 0xff]),
      Uint8List.fromList(utf8.encode(subkeyDomain)),
    ]),
  );
}

Uint8List sealDpk(int kind, Uint8List plaintext, Uint8List key32, Uint8List nonce12) {
  final header = Uint8List(20);
  header.setRange(0, 4, _dpkMagic);
  header[4] = kind & 0xff;
  header[5] = 0;
  header[6] = 0;
  header[7] = 0;
  header.setRange(8, 20, nonce12);

  final (:ciphertext, :tag) = chacha20Poly1305Encrypt(key32, nonce12, plaintext, header);
  return _concat([header, ciphertext, tag]);
}

Uint8List _buildBinaryArchive(List<File> files) {
  final builder = BytesBuilder(copy: false);
  builder.add(_u32Le(files.length));
  for (final f in files) {
    final nameBytes = utf8.encode(_baseName(f.path));
    final data = f.readAsBytesSync();
    builder.add(_u16Le(nameBytes.length));
    builder.add(nameBytes);
    builder.add(_u32Le(data.length));
    builder.add(data);
  }
  return builder.takeBytes();
}

String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

Uint8List _u16Le(int v) => Uint8List.fromList([v & 0xff, (v >> 8) & 0xff]);
Uint8List _u32Le(int v) => Uint8List.fromList([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);

Uint8List _randomBytes(Random rng, int len) {
  final out = Uint8List(len);
  for (var i = 0; i < len; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}

Uint8List hexToBytes(String hex) {
  final clean = hex.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
  if (clean.length.isOdd) return Uint8List(0);
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

Uint8List _concat(List<Uint8List> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.takeBytes();
}

Uint8List? _tryReadExistingSalt(File headerFile) {
  if (!headerFile.existsSync()) return null;
  final text = headerFile.readAsStringSync();
  List<int>? parseArr(String name) {
    final m = RegExp('k$name\\[32\\]\\s*=\\s*\\{([^}]*)\\}').firstMatch(text);
    if (m == null) return null;
    final vals = m.group(1)!.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).map(int.parse).toList();
    return vals.length == 32 ? vals : null;
  }

  final a = parseArr('SaltA');
  final b = parseArr('SaltB');
  final c = parseArr('SaltC');
  if (a == null || b == null || c == null) return null;
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    out[i] = a[i] ^ b[i] ^ ((c[i] + i * 17) & 0xff);
  }
  return out;
}

String _generateShieldSaltHeader(Random rng, Uint8List salt32) {
  final saltA = _randomBytes(rng, 32);
  final saltB = _randomBytes(rng, 32);
  final saltC = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    final target = salt32[i] ^ saltA[i] ^ saltB[i];
    saltC[i] = (target - i * 17) & 0xff;
  }

  String fmtArray(String name, Uint8List data) {
    final items = [for (final b in data) '0x${b.toRadixString(16).padLeft(2, '0')}'];
    return 'static constexpr uint8_t $name[${data.length}] = {${items.join(', ')}};';
  }

  final sb = StringBuffer()
    ..writeln('#pragma once')
    ..writeln('#include <cstdint>')
    ..writeln('#include <cstddef>')
    ..writeln('')
    ..writeln('// Auto-generated by tools/shield_pack.dart. Do not edit manually.')
    ..writeln(fmtArray('kSaltA', saltA))
    ..writeln(fmtArray('kSaltB', saltB))
    ..writeln(fmtArray('kSaltC', saltC))
    ..writeln('');

  void emitObf(String prefix, String plain) {
    final raw = Uint8List.fromList(utf8.encode(plain));
    final mask = _randomBytes(rng, raw.length);
    final enc = Uint8List(raw.length);
    final seed = rng.nextInt(251) + 1;
    for (var i = 0; i < raw.length; i++) {
      enc[i] = raw[i] ^ mask[i] ^ ((i * 29 + seed) & 0xff);
    }
    sb.writeln('static constexpr uint8_t ${prefix}Seed = 0x${seed.toRadixString(16).padLeft(2, '0')};');
    sb.writeln('static constexpr size_t ${prefix}Len = ${raw.length};');
    sb.writeln(fmtArray('${prefix}Data', enc));
    sb.writeln(fmtArray('${prefix}Mask', mask));
    sb.writeln('');
  }

  emitObf('kPkg', expectedPackage);
  emitObf('kCls', 'app/pockettavern/pocket_tavern/ShieldBridge');
  emitObf('kMtd', 'u');
  emitObf('kSig', '(Landroid/content/Context;I[B)[B');
  emitObf('kDom', subkeyDomain);
  emitObf('kMapsPath', '/proc/self/maps');
  emitObf('kCmdPath', '/proc/self/cmdline');
  emitObf('kStatPath', '/proc/self/status');
  emitObf('kTracerTok', 'TracerPid:');
  emitObf('kBaseApk', '/base.apk');

  const susTokens = [
    'frida',
    'gadget',
    'lsposed',
    'edxposed',
    'xposed',
    'substrate',
    'sigkill',
    'armhook',
    'dobby',
    'pine',
  ];
  for (var i = 0; i < susTokens.length; i++) {
    emitObf('kSus$i', susTokens[i]);
  }
  sb.writeln('static constexpr size_t kSusCount = ${susTokens.length};');
  return sb.toString();
}

// ---------------------------------------------------------------------------
// FIPS 180-4 SHA-256
// ---------------------------------------------------------------------------

const _sha256K = <int>[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

int _rotr32(int x, int n) => ((x & 0xffffffff) >>> n) | ((x << (32 - n)) & 0xffffffff);

Uint8List sha256Bytes(Uint8List data) {
  final bitLen = data.length * 8;
  final padLen = ((data.length + 9 + 63) ~/ 64) * 64;
  final padded = Uint8List(padLen);
  padded.setRange(0, data.length, data);
  padded[data.length] = 0x80;
  for (var i = 0; i < 8; i++) {
    padded[padLen - 1 - i] = (bitLen >> (i * 8)) & 0xff;
  }

  final h = Uint32List.fromList([
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]);
  final w = Uint32List(64);
  for (var offset = 0; offset < padLen; offset += 64) {
    for (var i = 0; i < 16; i++) {
      final p = offset + i * 4;
      w[i] = (padded[p] << 24) | (padded[p + 1] << 16) | (padded[p + 2] << 8) | padded[p + 3];
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr32(w[i - 15], 7) ^ _rotr32(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = _rotr32(w[i - 2], 17) ^ _rotr32(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }
    var a = h[0], b = h[1], c = h[2], d = h[3];
    var e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var i = 0; i < 64; i++) {
      final sum1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
      final ch = (e & f) ^ ((~e) & g);
      final temp1 = (hh + sum1 + ch + _sha256K[i] + w[i]) & 0xffffffff;
      final sum0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (sum0 + maj) & 0xffffffff;
      hh = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }
    h[0] = (h[0] + a) & 0xffffffff;
    h[1] = (h[1] + b) & 0xffffffff;
    h[2] = (h[2] + c) & 0xffffffff;
    h[3] = (h[3] + d) & 0xffffffff;
    h[4] = (h[4] + e) & 0xffffffff;
    h[5] = (h[5] + f) & 0xffffffff;
    h[6] = (h[6] + g) & 0xffffffff;
    h[7] = (h[7] + hh) & 0xffffffff;
  }

  final out = Uint8List(32);
  for (var i = 0; i < 8; i++) {
    out[i * 4] = (h[i] >> 24) & 0xff;
    out[i * 4 + 1] = (h[i] >> 16) & 0xff;
    out[i * 4 + 2] = (h[i] >> 8) & 0xff;
    out[i * 4 + 3] = h[i] & 0xff;
  }
  return out;
}

// ---------------------------------------------------------------------------
// RFC 8439 ChaCha20-Poly1305 AEAD
// ---------------------------------------------------------------------------

int _rotl32(int x, int n) => ((x << n) | ((x & 0xffffffff) >>> (32 - n))) & 0xffffffff;

int _load32Le(Uint8List b, int off) =>
    b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24);

void _quarterRound(Uint32List s, int a, int b, int c, int d) {
  s[a] = (s[a] + s[b]) & 0xffffffff;
  s[d] = _rotl32(s[d] ^ s[a], 16);
  s[c] = (s[c] + s[d]) & 0xffffffff;
  s[b] = _rotl32(s[b] ^ s[c], 12);
  s[a] = (s[a] + s[b]) & 0xffffffff;
  s[d] = _rotl32(s[d] ^ s[a], 8);
  s[c] = (s[c] + s[d]) & 0xffffffff;
  s[b] = _rotl32(s[b] ^ s[c], 7);
}

Uint8List _chacha20Block(Uint8List key32, int counter, Uint8List nonce12) {
  final state = Uint32List(16);
  state[0] = 0x61707865;
  state[1] = 0x3320646e;
  state[2] = 0x79622d32;
  state[3] = 0x6b206574;
  for (var i = 0; i < 8; i++) {
    state[4 + i] = _load32Le(key32, i * 4);
  }
  state[12] = counter & 0xffffffff;
  state[13] = _load32Le(nonce12, 0);
  state[14] = _load32Le(nonce12, 4);
  state[15] = _load32Le(nonce12, 8);

  final work = Uint32List.fromList(state);
  for (var i = 0; i < 10; i++) {
    _quarterRound(work, 0, 4, 8, 12);
    _quarterRound(work, 1, 5, 9, 13);
    _quarterRound(work, 2, 6, 10, 14);
    _quarterRound(work, 3, 7, 11, 15);
    _quarterRound(work, 0, 5, 10, 15);
    _quarterRound(work, 1, 6, 11, 12);
    _quarterRound(work, 2, 7, 8, 13);
    _quarterRound(work, 3, 4, 9, 14);
  }

  final out = Uint8List(64);
  for (var i = 0; i < 16; i++) {
    final v = (work[i] + state[i]) & 0xffffffff;
    out[i * 4] = v & 0xff;
    out[i * 4 + 1] = (v >> 8) & 0xff;
    out[i * 4 + 2] = (v >> 16) & 0xff;
    out[i * 4 + 3] = (v >> 24) & 0xff;
  }
  return out;
}

Uint8List _chacha20Xor(Uint8List key32, int initialCounter, Uint8List nonce12, Uint8List input) {
  final out = Uint8List(input.length);
  var counter = initialCounter;
  for (var off = 0; off < input.length; off += 64) {
    final block = _chacha20Block(key32, counter++, nonce12);
    final end = (off + 64 < input.length) ? off + 64 : input.length;
    for (var i = off; i < end; i++) {
      out[i] = input[i] ^ block[i - off];
    }
  }
  return out;
}

final BigInt _polyP = (BigInt.one << 130) - BigInt.from(5);
final BigInt _polyClamp = BigInt.parse('0ffffffc0ffffffc0ffffffc0fffffff', radix: 16);

BigInt _bytesToBigIntLe(Uint8List b, int start, int len) {
  var acc = BigInt.zero;
  for (var i = len - 1; i >= 0; i--) {
    acc = (acc << 8) | BigInt.from(b[start + i]);
  }
  return acc;
}

Uint8List _poly1305Tag(Uint8List oneTimeKey32, Uint8List aad, Uint8List ciphertext) {
  final r = _bytesToBigIntLe(oneTimeKey32, 0, 16) & _polyClamp;
  final s = _bytesToBigIntLe(oneTimeKey32, 16, 16);

  var acc = BigInt.zero;
  void updatePadded(Uint8List data) {
    final buf = Uint8List(16);
    for (var off = 0; off < data.length; off += 16) {
      final chunkLen = (off + 16 <= data.length) ? 16 : (data.length - off);
      buf.fillRange(0, 16, 0);
      buf.setRange(0, chunkLen, data, off);
      final n = _bytesToBigIntLe(buf, 0, 16) | (BigInt.one << 128);
      acc = ((acc + n) * r) % _polyP;
    }
  }

  updatePadded(aad);
  updatePadded(ciphertext);

  final lens = Uint8List(16);
  final aadLen = aad.length;
  final ctLen = ciphertext.length;
  for (var i = 0; i < 8; i++) {
    lens[i] = (aadLen >> (i * 8)) & 0xff;
    lens[8 + i] = (ctLen >> (i * 8)) & 0xff;
  }
  final nLen = _bytesToBigIntLe(lens, 0, 16) | (BigInt.one << 128);
  acc = ((acc + nLen) * r) % _polyP;

  final tagInt = (acc + s) & ((BigInt.one << 128) - BigInt.one);
  final out = Uint8List(16);
  var tmp = tagInt;
  for (var i = 0; i < 16; i++) {
    out[i] = (tmp & BigInt.from(0xff)).toInt();
    tmp >>= 8;
  }
  return out;
}

({Uint8List ciphertext, Uint8List tag}) chacha20Poly1305Encrypt(
  Uint8List key32,
  Uint8List nonce12,
  Uint8List plaintext,
  Uint8List aad,
) {
  final otk = _chacha20Block(key32, 0, nonce12).sublist(0, 32);
  final ct = _chacha20Xor(key32, 1, nonce12, plaintext);
  final tag = _poly1305Tag(otk, aad, ct);
  return (ciphertext: ct, tag: tag);
}

Uint8List? chacha20Poly1305Decrypt(
  Uint8List key32,
  Uint8List nonce12,
  Uint8List ciphertext,
  Uint8List aad,
  Uint8List tag16,
) {
  if (tag16.length != 16) return null;
  final otk = _chacha20Block(key32, 0, nonce12).sublist(0, 32);
  final expected = _poly1305Tag(otk, aad, ciphertext);
  var diff = 0;
  for (var i = 0; i < 16; i++) {
    diff |= expected[i] ^ tag16[i];
  }
  if (diff != 0) return null;
  return _chacha20Xor(key32, 1, nonce12, ciphertext);
}
