import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../chat/model_popover.dart' show askName;
import '../core/settings.dart';
import '../core/sheet.dart';
import '../core/swipe_actions.dart';
import '../core/tokens.dart';
import '../core/widgets.dart';
import '../llm/deepseek_source.dart';
import '../llm/key_detect.dart';
import '../llm/key_profiles.dart';
import '../llm/model_catalog.dart';
import '../llm/providers_table.dart';
import 'key_card.dart';

class KeyProfilesPanel extends ConsumerStatefulWidget {
  const KeyProfilesPanel({super.key});

  @override
  ConsumerState<KeyProfilesPanel> createState() => _KeyProfilesPanelState();
}

class _KeyProfilesPanelState extends ConsumerState<KeyProfilesPanel> {
  String? _open, _advanced, _error;
  final _balance = <String, String>{};
  DetectedKey? _waiting;
  String? _waitingFor;
  bool _busy = false;
  final _address = TextEditingController();

  @override
  void initState() {
    super.initState();
    // 打开就把官方钥匙的余额查好放到卡面上；没拉过模型的顺手补上，都不花钱。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final p in ref.read(keyProfilesProvider).profiles) {
        final key = p.activeKey;
        if (key == null) continue;
        if (p.deepSeek) _checkBalance(p, quiet: true);
        if (p.models.isEmpty && p.baseUrl.isNotEmpty) _verify(p, key, quiet: true);
      }
    });
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _paste([KeyProfile? target]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _waiting = null;
      _waitingFor = null;
    });
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final detected = detectKey(clip?.text ?? '');
      if (detected == null || detected.webCredential) {
        setState(
          () => _error = detected?.webCredential == true
              ? webCredentialHint
              : '剪贴板里没找到钥匙',
        );
        return;
      }
      var resolved = detected;
      if (target != null && target.baseUrl.isNotEmpty) {
        resolved = (
          key: detected.key,
          provider: target.provider,
          baseUrl: target.baseUrl,
          siteUrl: target.siteUrl,
          name: target.name,
          webCredential: false,
        );
      } else if (detected.provider == null) {
        final client = http.Client();
        final String? provider;
        try {
          provider = await probeKey(detected.key, client);
        } finally {
          client.close();
        }
        if (!mounted) return;
        if (provider != null) {
          final platform = keyPlatforms[provider]!;
          resolved = (
            key: detected.key,
            provider: provider,
            baseUrl: platform.baseUrl,
            siteUrl: null,
            name: platform.name,
            webCredential: false,
          );
        }
      }
      if (resolved.baseUrl == null) {
        setState(() {
          _error = unknownKeyHint;
          _waiting = resolved;
          _waitingFor = target?.id;
          _address.clear();
        });
        return;
      }
      await _import(resolved, target?.id);
    } catch (_) {
      if (mounted) setState(() => _error = '钥匙没存好，再试一次');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import(DetectedKey detected, String? id) async {
    final store = ref.read(keyProfilesProvider.notifier);
    final result = await store.importKey(detected, profileId: id);
    if (!mounted) return;
    setState(() {
      _open = result.profile.id;
      _waiting = null;
      _waitingFor = null;
      _error = null;
    });
    await _verify(result.profile, detected.key);
  }

  Future<void> _checkBalance(KeyProfile profile, {bool quiet = false}) async {
    final key = profile.activeKey;
    if (key == null) return;
    try {
      final balance = await DeepSeekSource(key).balance();
      if (mounted) setState(() => _balance[profile.id] = balance.text);
    } catch (_) {
      if (mounted && !quiet) showToast(context, '没查到余额，点一下再试');
    }
  }

  Future<void> _verify(KeyProfile profile, String key, {bool quiet = false}) async {
    try {
      final source = DeepSeekSource(
        key,
        base: profile.baseUrl,
        platform: profile.provider,
      );
      final models = chatModelsOf(await source.listModels());
      if (!mounted) return;
      await ref
          .read(keyProfilesProvider.notifier)
          .change(
            (data) => (
              (
                profiles: [
                  for (final p in data.profiles)
                    if (p.id == profile.id &&
                        p.baseUrl == profile.baseUrl &&
                        p.keys.contains(key))
                      p.edit({'models': models})
                    else
                      p,
                ],
                active: data.active,
              ),
              null,
            ),
          );
      if (mounted && !quiet) showToast(context, '可以用了');
    } catch (_) {
      if (mounted && !quiet) showToast(context, '已保存，暂时没验证成功');
    }
  }

  Future<void> _manualImport() async {
    final detected = _waiting;
    if (detected == null || _busy) return;
    final resolved = describeKey(detected.key, url: _address.text.trim());
    if (resolved.baseUrl == null) {
      setState(() => _error = '请填有效的 HTTPS 地址');
      return;
    }
    setState(() => _busy = true);
    try {
      await _import(resolved, _waitingFor);
    } catch (_) {
      if (mounted) setState(() => _error = '钥匙没存好，再试一次');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(
    KeyProfile profile,
    String field,
    String initial,
    String title,
  ) async {
    final raw = await askName(context, initial, title: title);
    if (raw == null || !mounted) return;
    final value = redactKeys(raw.trim());
    if (field == 'name' && value.isEmpty) return;
    final store = ref.read(keyProfilesProvider.notifier);
    final current = ref
        .read(keyProfilesProvider)
        .profiles
        .where((p) => p.id == profile.id)
        .firstOrNull;
    if (current == null) return;
    final Object? next = switch (field) {
      'baseUrl' => normalizeKeyBase(value),
      'siteUrl' => value.isEmpty ? null : keyEndpoint(value)?.toString(),
      _ => value,
    };
    if (field != 'name' && value.isNotEmpty && next == null ||
        field == 'baseUrl' && next == null) {
      showToast(context, '请填有效的 HTTPS 地址');
      return;
    }
    final changes = <String, Object?>{field: next};
    if (field == 'baseUrl' && next != current.baseUrl) {
      changes['provider'] =
          keyPlatforms.entries
              .where((entry) => entry.value.baseUrl == next)
              .firstOrNull
              ?.key ??
          'compatible';
      changes['models'] = <String>[];
    }
    try {
      await store.put(current.edit(changes));
    } catch (_) {
      if (mounted) showToast(context, '没存好，再试一次');
    }
  }

  Future<void> _remove(KeyProfile profile, int index) async {
    final store = ref.read(keyProfilesProvider.notifier);
    final previous = ref.read(keyProfilesProvider).active;
    final id = profile.keyIdAt(index);
    try {
      await store.removeKey(profile.id, id);
      if (!mounted) return;
      showToast(
        context,
        '已移除钥匙',
        action: '撤销',
        onAction: () async {
          try {
            await store.change((data) {
              final current = data.profiles
                  .where((p) => p.id == profile.id)
                  .firstOrNull;
              if (current == null ||
                  current.keys.contains(profile.keys[index])) {
                return (data, null);
              }
              final at = index.clamp(0, current.keys.length);
              final keys = [...current.keys]..insert(at, profile.keys[index]);
              final ids = [
                for (var i = 0; i < current.keys.length; i++)
                  current.keyIdAt(i),
              ]..insert(at, id);
              final restored = current.edit({
                'keys': keys,
                'keyIds': ids,
                'activeKeyIndex': current.keys.isEmpty
                    ? 0
                    : current.activeKeyIndex +
                          (at <= current.activeKeyIndex ? 1 : 0),
              });
              return (
                (
                  profiles: [
                    for (final p in data.profiles)
                      p.id == profile.id ? restored : p,
                  ],
                  active: data.active ?? previous,
                ),
                null,
              );
            });
          } catch (_) {
            if (mounted) showToast(context, '没能撤销，再试一次');
          }
        },
      );
    } catch (_) {
      if (mounted) showToast(context, '没能移除，再试一次');
    }
  }

  Widget _buildDetail(
    BuildContext context,
    KeyProfile p,
    KeyProfiles profiles,
    KeyProfilesNotifier store,
    bool motion,
  ) {
    final t = Tok.of(context);
    final rows = <Widget>[
      for (var i = 0; i < p.keys.length; i++)
        SwipeActions(
          key: ValueKey(p.keyIdAt(i)),
          leftOnly: true,
          actions: [
            SwipeAction(
              icon: Icons.delete_outline_rounded,
              label: '删除',
              color: t.seal,
              onTap: () => _remove(p, i),
            ),
          ],
          child: SheetListRow(
            title: maskKey(p.keys[i]),
            icon: Icons.key_rounded,
            chevron: false,
            value: p.activeKeyIndex == i ? '当前钥匙' : '设为当前',
            onTap: () async {
              try {
                await store.selectKey(p.id, p.keyIdAt(i));
              } catch (_) {
                if (context.mounted) showToast(context, '没切换成功，再试一次');
              }
            },
          ),
        ),
      SheetListRow(
        title: '添加钥匙',
        icon: Icons.add_rounded,
        onTap: _busy ? null : () => _paste(p),
      ),
      if (profiles.profiles.length > 1 &&
          p.id != profiles.active &&
          p.activeKey != null &&
          p.baseUrl.isNotEmpty)
        SheetListRow(
          title: '用这组钥匙',
          icon: Icons.check_circle_outline_rounded,
          chevron: false,
          onTap: () async {
            try {
              await store.use(p.id);
            } catch (_) {
              if (context.mounted) showToast(context, '没切换成功，再试一次');
            }
          },
        ),
      SheetListRow(
        title: '可用模型',
        icon: Icons.chat_bubble_outline_rounded,
        value: '${p.models.length} 个',
        chevron: false,
      ),
      if (p.deepSeek && p.activeKey != null)
        SheetListRow(
          title: '余额',
          icon: Icons.account_balance_wallet_outlined,
          value: _balance[p.id] ?? '查询',
          chevron: false,
          onTap: () => _checkBalance(p),
        ),
      if ((p.siteUrl ??
              (p.deepSeek ? 'https://platform.deepseek.com/top_up' : null))
          case final url?)
        SheetListRow(
          title: '去充值',
          icon: Icons.open_in_new_rounded,
          onTap: () async {
            final uri = keyEndpoint(url);
            final opened =
                uri != null &&
                await launchUrl(
                  uri,
                  mode: LaunchMode.externalApplication,
                ).catchError((_) => false);
            if (!opened && context.mounted) showToast(context, '没打开浏览器');
          },
        ),
      SheetListRow(
        title: '高级',
        icon: Icons.tune_rounded,
        trailing: Icon(
          _advanced == p.id
              ? Icons.expand_less_rounded
              : Icons.expand_more_rounded,
          size: Tok.rowIconSize,
          color: t.label3,
        ),
        onTap: () =>
            setState(() => _advanced = _advanced == p.id ? null : p.id),
      ),
    ];

    final advancedRows = <Widget>[
      SheetListRow(
        title: '配置名',
        subtitle: p.name,
        indent: 8,
        onTap: () => _edit(p, 'name', p.name, '配置名'),
      ),
      SheetListRow(
        title: '接口地址',
        subtitle: p.baseUrl.isEmpty ? unknownKeyHint : p.baseUrl,
        indent: 8,
        onTap: () => _edit(p, 'baseUrl', p.baseUrl, '接口地址'),
      ),
      SheetListRow(
        title: '站点链接',
        subtitle: p.siteUrl,
        indent: 8,
        onTap: () => _edit(p, 'siteUrl', p.siteUrl ?? '', '站点链接'),
      ),
      if (p.activeKey case final key?)
        if (p.baseUrl.isNotEmpty)
          SheetListRow(title: '检查钥匙', indent: 8, onTap: () => _verify(p, key)),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0)
            Divider(
              height: .5,
              thickness: .5,
              indent: Tok.rowTextInset,
              color: t.sep,
            ),
          rows[i],
        ],
        AnimatedSize(
          duration: motion ? const Duration(milliseconds: 240) : Duration.zero,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _advanced == p.id
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final row in advancedRows) ...[
                      Divider(
                        height: .5,
                        thickness: .5,
                        indent: Tok.rowInset + 8,
                        color: t.sep,
                      ),
                      row,
                    ],
                  ],
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Future<void> _useProfile(String id) async {
    final data = ref.read(keyProfilesProvider);
    final target = data.profiles.where((p) => p.id == id).firstOrNull;
    if (target == null || target.id == data.active) return;
    if (target.activeKey == null || target.baseUrl.isEmpty) return;
    try {
      await ref.read(keyProfilesProvider.notifier).use(id);
    } catch (_) {
      if (mounted) showToast(context, '没切换成功，再试一次');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tok.of(context);
    final profiles = ref.watch(keyProfilesProvider);
    final motion = ref.watch(settingsProvider.select((s) => s.motion));
    final store = ref.read(keyProfilesProvider.notifier);

    final cards = profiles.profiles;
    final openId = cards.any((p) => p.id == _open) ? _open : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cards.isEmpty)
          const SheetSection(
            padding: 0,
            children: [
              SheetListRow(
                title: '还没有钥匙',
                subtitle: '点下面把钥匙贴进来，会自动认出平台',
                enabled: false,
              ),
            ],
          )
        else if (cards.length == 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 20),
            child: KeyCard(
              profile: cards.single,
              balance: _balance[cards.single.id],
              active:
                  cards.single.id == profiles.active &&
                  cards.single.activeKey != null,
              expanded: true,
              detail: _buildDetail(
                context,
                cards.single,
                profiles,
                store,
                motion,
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(bottom: 20),
            child: _KeyCardWallet(
              profiles: cards,
              balances: _balance,
              activeId: profiles.active,
              openId: openId,
              motion: motion,
              onUse: _useProfile,
              onToggle: (id) => setState(() {
                if (openId != null) {
                  _open = null;
                  _advanced = null;
                } else {
                  _open = id;
                }
              }),
              detailBuilder: (p) =>
                  _buildDetail(context, p, profiles, store, motion),
            ),
          ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Text(error, style: t.rowSubtitleStyle),
          ),
        if (_waiting != null) ...[
          TextField(
            controller: _address,
            keyboardType: TextInputType.url,
            decoration: fieldDeco(context, 'https://站点地址/v1'),
          ),
          const SizedBox(height: 8),
          PrimaryButton(label: '保存地址和钥匙', onTap: _busy ? null : _manualImport),
          const SizedBox(height: 12),
        ],
        Align(
          alignment: Alignment.center,
          child: PrimaryButton(
            label: _busy ? '正在识别…' : '粘贴钥匙',
            icon: Icons.content_paste_rounded,
            onTap: _busy ? null : _paste,
          ),
        ),
        const SizedBox(height: 20),
      ],
    );
  }
}

class _KeyCardWallet extends StatefulWidget {
  const _KeyCardWallet({
    required this.profiles,
    required this.balances,
    required this.activeId,
    required this.openId,
    required this.motion,
    required this.onUse,
    required this.onToggle,
    required this.detailBuilder,
  });

  final List<KeyProfile> profiles;
  final Map<String, String> balances;
  final String? activeId;
  final String? openId;
  final bool motion;
  final ValueChanged<String> onUse;
  final ValueChanged<String> onToggle;
  final Widget Function(KeyProfile) detailBuilder;

  @override
  State<_KeyCardWallet> createState() => _KeyCardWalletState();
}

class _CardPose {
  const _CardPose({
    required this.y,
    required this.scale,
    required this.opacity,
    required this.zDepth,
  });

  final double y;
  final double scale;
  final double opacity;
  final double zDepth;
}

class _KeyCardWalletState extends State<_KeyCardWallet>
    with TickerProviderStateMixin {
  static const _openSpring = SpringDescription(
    mass: 1,
    stiffness: 360,
    damping: 28,
  );
  static const _closeSpring = SpringDescription(
    mass: 1,
    stiffness: 380,
    damping: 32,
  );
  static const _wheelSpring = SpringDescription(
    mass: 1,
    stiffness: 360,
    damping: 30,
  );

  static const _swipeDistanceFraction = 1 / 3;
  static const _swipeVelocityThreshold = 360.0;
  static const _wheelHoldDuration = Duration(milliseconds: 350);
  static const _wheelStepPx = 70.0;
  static const _scaleStep = 0.04;
  static const _minScale = 0.85;
  static const _opacityStep = 0.18;
  static const _minOpacity = 0.35;

  final _stackKey = GlobalKey();

  late final AnimationController _openController =
      AnimationController.unbounded(
        vsync: this,
        value: widget.openId != null ? 1 : 0,
      )..addStatusListener(_onOpenStatus);

  late final AnimationController _wheelController;

  String? _animatingId;
  String? _frontId;
  int _targetPos = 0;

  bool _isSwiping = false;
  int _swipeBaseIndex = 0;
  double _swipeAccumDy = 0;

  bool _inWheelMode = false;
  double _wheelStartPos = 0;
  double _wheelStartGlobalY = 0;
  int _lastWheelDetent = 0;

  bool get _gesturesEnabled =>
      widget.profiles.length > 1 &&
      widget.openId == null &&
      _animatingId == null;

  static int _mod(int value, int n) {
    if (n <= 0) return 0;
    final r = value % n;
    return r < 0 ? r + n : r;
  }

  static int _indexOfId(String? id, List<KeyProfile> list) {
    if (id == null) return -1;
    return list.indexWhere((p) => p.id == id);
  }

  @override
  void initState() {
    super.initState();
    _animatingId = widget.openId;
    final initialIdx = _resolveInitialIndex();
    _targetPos = initialIdx;
    _frontId = widget.profiles.isEmpty ? null : widget.profiles[initialIdx].id;
    _wheelController = AnimationController.unbounded(
      vsync: this,
      value: initialIdx.toDouble(),
    )..addStatusListener(_onWheelStatus);
  }

  int _resolveInitialIndex() {
    if (widget.profiles.isEmpty) return 0;
    final activeIdx = _indexOfId(widget.activeId, widget.profiles);
    return activeIdx >= 0 ? activeIdx : 0;
  }

  void _onOpenStatus(AnimationStatus status) {
    if ((status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) &&
        widget.openId == null &&
        _animatingId != null &&
        _openController.value.abs() < .01) {
      setState(() => _animatingId = null);
    }
  }

  void _onWheelStatus(AnimationStatus status) {
    if ((status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) &&
        !_isSwiping &&
        !_inWheelMode &&
        widget.profiles.isNotEmpty) {
      final count = widget.profiles.length;
      final normalized = _mod(_targetPos, count);
      if ((_wheelController.value - normalized).abs() > 1e-4) {
        _wheelController.value = normalized.toDouble();
      }
      _targetPos = normalized;
    }
  }

  @override
  void didUpdateWidget(covariant _KeyCardWallet oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncOpenState(oldWidget);
    _syncWheelState(oldWidget);
  }

  void _syncOpenState(_KeyCardWallet oldWidget) {
    final stillExists =
        _animatingId != null &&
        widget.profiles.any((p) => p.id == _animatingId);
    if (!stillExists && widget.openId == null) {
      _openController.stop();
      _animatingId = null;
      _openController.value = 0;
      return;
    }
    if (widget.openId != null && (_isSwiping || _inWheelMode)) {
      _isSwiping = false;
      _inWheelMode = false;
      _settleToTarget(_wheelController.value.round(), velocity: 0, notify: false);
    }
    if (!widget.motion) {
      _openController.stop();
      _animatingId = widget.openId;
      _openController.value = widget.openId != null ? 1 : 0;
      return;
    }
    if (widget.openId != oldWidget.openId) {
      if (widget.openId != null) {
        _animatingId = widget.openId;
        final from = oldWidget.openId != null && _openController.value > .9
            ? .85
            : _openController.value;
        _openController.animateWith(SpringSimulation(_openSpring, from, 1, 0));
      } else {
        _openController.animateWith(
          SpringSimulation(_closeSpring, _openController.value, 0, 0),
        );
      }
    }
  }

  void _syncWheelState(_KeyCardWallet oldWidget) {
    final count = widget.profiles.length;
    if (count == 0) {
      _wheelController.stop();
      _frontId = null;
      _targetPos = 0;
      _wheelController.value = 0;
      return;
    }

    // 先处理列表增删导致当前前排卡片下标偏移的情况，保持视觉稳定。
    final prevIdx = _indexOfId(_frontId, oldWidget.profiles);
    final nextIdx = _indexOfId(_frontId, widget.profiles);
    if (nextIdx < 0) {
      final fallback = _resolveInitialIndex();
      _wheelController.stop();
      _targetPos = fallback;
      _frontId = widget.profiles[fallback].id;
      _wheelController.value = fallback.toDouble();
    } else if (nextIdx != prevIdx) {
      _wheelController.stop();
      _targetPos = nextIdx;
      _wheelController.value = nextIdx.toDouble();
    }

    // 外部切了 active（比如在详情里点了「用这组钥匙」或新导入）时滚动到那张卡。
    if (widget.activeId != oldWidget.activeId &&
        widget.activeId != null &&
        widget.activeId != _frontId &&
        !_isSwiping &&
        !_inWheelMode) {
      final activeIdx = _indexOfId(widget.activeId, widget.profiles);
      if (activeIdx >= 0) {
        _animateToIndex(activeIdx);
      }
    }

    if (!widget.motion && _wheelController.isAnimating) {
      _wheelController.stop();
      final normalized = _mod(_targetPos, count);
      _targetPos = normalized;
      _wheelController.value = normalized.toDouble();
    }
  }

  @override
  void dispose() {
    _openController.dispose();
    _wheelController.dispose();
    super.dispose();
  }

  _RenderWalletStack? get _stackRender {
    final obj = _stackKey.currentContext?.findRenderObject();
    return obj is _RenderWalletStack && obj.hasSize ? obj : null;
  }

  double get _measuredCardHeight =>
      _stackRender?.cardHeight ?? KeyCard.faceMinHeight;

  bool _isOnFrontCard(Offset globalPosition) {
    if (!_gesturesEnabled) return false;
    final render = _stackRender;
    if (render == null) return false;
    final local = render.globalToLocal(globalPosition);
    return local.dy >= render.frontTopY - 8 && local.dy <= render.size.height;
  }

  bool _canStartWheel(Offset globalPosition) {
    if (!_gesturesEnabled) return false;
    return _stackRender != null;
  }

  void _animateToIndex(int index) {
    final count = widget.profiles.length;
    if (count <= 1) return;
    final currentRounded = _wheelController.value.round();
    final currentMod = _mod(currentRounded, count);
    var delta = (index - currentMod) % count;
    if (delta > count / 2) delta -= count;
    _settleToTarget(currentRounded + delta, velocity: 0, notify: false);
  }

  void _settleToTarget(
    int target, {
    required double velocity,
    required bool notify,
  }) {
    final count = widget.profiles.length;
    if (count == 0) return;
    final normalized = _mod(target, count);
    final targetProfile = widget.profiles[normalized];
    _targetPos = target;
    _frontId = targetProfile.id;

    if (!widget.motion) {
      _wheelController.stop();
      _targetPos = normalized;
      _wheelController.value = normalized.toDouble();
    } else if ((_wheelController.value - target).abs() < 1e-4 &&
        velocity.abs() < 1e-2) {
      _wheelController.stop();
      _targetPos = normalized;
      _wheelController.value = normalized.toDouble();
    } else {
      _wheelController.animateWith(
        SpringSimulation(
          _wheelSpring,
          _wheelController.value,
          target.toDouble(),
          velocity,
        ),
      );
    }

    if (notify) {
      widget.onUse(targetProfile.id);
    }
  }

  double _rubberBandDelta(double raw) {
    const limit = 0.85;
    final abs = raw.abs();
    if (abs <= limit) return raw;
    final damped = limit + 0.20 * (1.0 - math.exp(-(abs - limit) * 3.0));
    return raw.isNegative ? -damped : damped;
  }

  void _onSwipeStart(DragStartDetails details) {
    if (!_gesturesEnabled) return;
    _wheelController.stop();
    _isSwiping = true;
    _swipeBaseIndex = _wheelController.value.round();
    _swipeAccumDy = 0;
  }

  void _onSwipeUpdate(DragUpdateDetails details) {
    if (!_isSwiping || !_gesturesEnabled) return;
    _swipeAccumDy += details.delta.dy;
    if (!widget.motion) return;
    final unit = math.max(_measuredCardHeight, KeyCard.faceMinHeight);
    _wheelController.value =
        _swipeBaseIndex + _rubberBandDelta(_swipeAccumDy / unit);
  }

  void _onSwipeEnd(DragEndDetails details) {
    if (!_isSwiping) return;
    _isSwiping = false;
    final unit = math.max(_measuredCardHeight, KeyCard.faceMinHeight);
    final distanceThreshold = unit * _swipeDistanceFraction;
    final vy = details.velocity.pixelsPerSecond.dy;

    var step = 0;
    if (vy >= _swipeVelocityThreshold && _swipeAccumDy > -12) {
      step = 1;
    } else if (vy <= -_swipeVelocityThreshold && _swipeAccumDy < 12) {
      step = -1;
    } else if (_swipeAccumDy >= distanceThreshold) {
      step = 1;
    } else if (_swipeAccumDy <= -distanceThreshold) {
      step = -1;
    }

    if (step != 0) {
      HapticFeedback.selectionClick();
    }
    final velocity = (vy / unit).clamp(-5.0, 5.0);
    _settleToTarget(
      _swipeBaseIndex + step,
      velocity: velocity,
      notify: step != 0,
    );
  }

  void _onSwipeCancel() {
    if (!_isSwiping) return;
    _isSwiping = false;
    _settleToTarget(_swipeBaseIndex, velocity: 0, notify: false);
  }

  void _onWheelStart(LongPressStartDetails details) {
    if (!_gesturesEnabled) return;
    _wheelController.stop();
    _isSwiping = false;
    _inWheelMode = true;
    _wheelStartPos = _wheelController.value;
    _wheelStartGlobalY = details.globalPosition.dy;
    _lastWheelDetent = _wheelController.value.round();
    HapticFeedback.selectionClick();
  }

  void _onWheelUpdate(LongPressMoveUpdateDetails details) {
    if (!_inWheelMode || !_gesturesEnabled) return;
    final dy = details.globalPosition.dy - _wheelStartGlobalY;
    final nextPos = _wheelStartPos + dy / _wheelStepPx;
    final detent = nextPos.round();
    if (detent != _lastWheelDetent) {
      _lastWheelDetent = detent;
      HapticFeedback.selectionClick();
    }
    _wheelController.value = widget.motion ? nextPos : detent.toDouble();
  }

  void _onWheelEnd(LongPressEndDetails details) => _finishWheel();

  void _onWheelCancel() => _finishWheel();

  void _finishWheel() {
    if (!_inWheelMode) return;
    _inWheelMode = false;
    final target = _wheelController.value.round();
    _settleToTarget(target, velocity: 0, notify: true);
  }

  void _onTapCard(KeyProfile p, int index) {
    if (widget.openId != null) {
      widget.onToggle(p.id);
      return;
    }
    final count = widget.profiles.length;
    if (count <= 1) {
      widget.onToggle(p.id);
      return;
    }
    final frontIdx = _mod(_targetPos, count);
    if (index == frontIdx) {
      if (_wheelController.isAnimating) {
        _wheelController.stop();
        _wheelController.value = frontIdx.toDouble();
        _targetPos = frontIdx;
      }
      widget.onToggle(p.id);
      return;
    }
    _animateToIndex(index);
    widget.onUse(p.id);
  }

  static double _peekStep(int layer, double textScale) {
    final base = switch (layer) {
      0 => KeyCard.peekHeight,
      1 => 40.0,
      2 => 30.0,
      _ => math.max(20.0, 30.0 - (layer - 2) * 6.0),
    };
    return base * textScale;
  }

  static List<double> _buildYTable(int count, double textScale) {
    if (count <= 1) return const [0.0];
    final table = List<double>.filled(count, 0.0);
    for (var k = count - 2; k >= 0; k--) {
      table[k] = table[k + 1] + _peekStep(k, textScale);
    }
    return table;
  }

  static double _yAtDepth(double depth, List<double> yTable) {
    if (yTable.length <= 1) return 0;
    final clamped = depth.clamp(0.0, (yTable.length - 1).toDouble());
    final lo = clamped.floor();
    final hi = clamped.ceil();
    if (lo == hi) return yTable[lo];
    return lerpDouble(yTable[lo], yTable[hi], clamped - lo)!;
  }

  static _CardPose _poseForCard({
    required int index,
    required double wheelPos,
    required int count,
    required List<double> yTable,
    required double textScale,
  }) {
    if (count <= 1) {
      return const _CardPose(y: 0, scale: 1, opacity: 1, zDepth: 0);
    }

    var raw = (index - wheelPos) % count;
    if (raw < 0 || raw >= count) raw = 0;

    final maxDepth = count - 1;
    if (raw <= maxDepth) {
      return _CardPose(
        y: _yAtDepth(raw, yTable),
        scale: (1.0 - raw * _scaleStep).clamp(_minScale, 1.0),
        opacity: (1.0 - raw * _opacityStep).clamp(_minOpacity, 1.0),
        zDepth: raw,
      );
    }

    // 循环退场/进场区：w = 0 在最前面，w = 1 在最后面。
    final w = (count - raw).clamp(0.0, 1.0);
    final yFront = yTable.first;
    final yBack = yTable.last;
    final pullDrop = 26.0 * textScale;
    const peelEnd = 0.45;
    final double y;
    if (w <= peelEnd) {
      final u = w / peelEnd;
      y = yFront + pullDrop * math.sin(u * math.pi * 0.5);
    } else {
      final u = (w - peelEnd) / (1.0 - peelEnd);
      final eased = 0.5 - 0.5 * math.cos(u * math.pi);
      y = lerpDouble(yFront + pullDrop, yBack, eased)!;
    }

    final backScale = (1.0 - maxDepth * _scaleStep).clamp(_minScale, 1.0);
    final scale =
        lerpDouble(1.0, backScale, Curves.easeInOutCubic.transform(w))! -
        math.sin(w * math.pi) * 0.03;

    final backOpacity = (1.0 - maxDepth * _opacityStep).clamp(_minOpacity, 1.0);
    final baseOpacity = lerpDouble(
      1.0,
      backOpacity,
      Curves.easeInOut.transform(w),
    )!;
    final dip = 0.42 * math.pow(math.sin(w * math.pi), 1.6);
    final opacity = (baseOpacity - dip).clamp(0.20, 1.0);

    // w < 0.5 仍在最前（zDepth < 0，最后绘制）；w >= 0.5 退到所有卡片后面（最先绘制）。
    final zDepth = w < 0.5 ? -w : count + (1.0 - w);
    return _CardPose(y: y, scale: scale, opacity: opacity, zDepth: zDepth);
  }

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context)
        .scale(1)
        .clamp(1.0, 1.35);
    final tuckedPeek = 48.0 * textScale;
    final count = widget.profiles.length;
    final yTable = _buildYTable(count, textScale);
    final frontTopY = yTable.first;

    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: <Type, GestureRecognizerFactory>{
        _WalletVerticalDragRecognizer:
            GestureRecognizerFactoryWithHandlers<_WalletVerticalDragRecognizer>(
              () => _WalletVerticalDragRecognizer(
                shouldAcceptPointer: _isOnFrontCard,
              ),
              (instance) {
                instance
                  ..shouldAcceptPointer = _isOnFrontCard
                  ..onStart = _onSwipeStart
                  ..onUpdate = _onSwipeUpdate
                  ..onEnd = _onSwipeEnd
                  ..onCancel = _onSwipeCancel;
              },
            ),
        _WalletLongPressRecognizer:
            GestureRecognizerFactoryWithHandlers<_WalletLongPressRecognizer>(
              () => _WalletLongPressRecognizer(
                duration: _wheelHoldDuration,
                shouldAcceptPointer: _canStartWheel,
              ),
              (instance) {
                instance
                  ..shouldAcceptPointer = _canStartWheel
                  ..onLongPressStart = _onWheelStart
                  ..onLongPressMoveUpdate = _onWheelUpdate
                  ..onLongPressEnd = _onWheelEnd
                  ..onLongPressCancel = _onWheelCancel;
              },
            ),
      },
      child: AnimatedBuilder(
        animation: Listenable.merge([_openController, _wheelController]),
        builder: (context, _) {
          final openProgress = _openController.value;
          final wheelPos = _wheelController.value;
          final activeOpenId = widget.openId ?? _animatingId;
          final selectedIndex = activeOpenId == null
              ? null
              : widget.profiles.indexWhere((p) => p.id == activeOpenId);
          final validSelected = selectedIndex != null && selectedIndex >= 0
              ? selectedIndex
              : null;
          final clampedOpen = openProgress.clamp(0.0, 1.0);

          final poses = [
            for (var i = 0; i < count; i++)
              _poseForCard(
                index: i,
                wheelPos: wheelPos,
                count: count,
                yTable: yTable,
                textScale: textScale,
              ),
          ];

          final collapsedOrder = List<int>.generate(count, (i) => i)
            ..sort((a, b) => poses[b].zDepth.compareTo(poses[a].zDepth));

          return _WalletStackLayout(
            key: _stackKey,
            collapsedY: [for (final pose in poses) pose.y],
            collapsedOrder: collapsedOrder,
            frontTopY: frontTopY,
            tuckedPeek: tuckedPeek,
            gap: 14,
            selectedIndex: validSelected,
            progress: openProgress,
            children: [
              for (var i = 0; i < count; i++)
                Builder(
                  builder: (context) {
                    final p = widget.profiles[i];
                    final pose = poses[i];
                    final isSelected = validSelected == i;
                    final scale = validSelected == null
                        ? pose.scale
                        : isSelected
                        ? lerpDouble(pose.scale, 1.0, clampedOpen)! +
                              math.sin(clampedOpen * math.pi) * .015
                        : lerpDouble(pose.scale, .96, clampedOpen)!;
                    final opacity = validSelected == null
                        ? pose.opacity
                        : isSelected
                        ? lerpDouble(pose.opacity, 1.0, clampedOpen)!
                        : lerpDouble(pose.opacity, .86, clampedOpen)!;

                    return Transform.scale(
                      scale: scale,
                      alignment: Alignment.topCenter,
                      child: Opacity(
                        opacity: opacity.clamp(0.0, 1.0),
                        child: KeyCard(
                          key: ValueKey(p.id),
                          profile: p,
                          balance: widget.balances[p.id],
                          active:
                              p.id == widget.activeId && p.activeKey != null,
                          expanded: isSelected && widget.openId == p.id,
                          collapsible: true,
                          elevated: isSelected && clampedOpen > .2,
                          detailProgress: isSelected ? clampedOpen : 0,
                          detail: isSelected && clampedOpen > 0
                              ? widget.detailBuilder(p)
                              : null,
                          onTap: () => _onTapCard(p, i),
                        ),
                      ),
                    );
                  },
                ),
            ],
          );
        },
      ),
    );
  }
}

class _WalletVerticalDragRecognizer extends VerticalDragGestureRecognizer {
  _WalletVerticalDragRecognizer({required this.shouldAcceptPointer});

  bool Function(Offset globalPosition) shouldAcceptPointer;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (!shouldAcceptPointer(event.position)) return;
    super.addAllowedPointer(event);
  }
}

class _WalletLongPressRecognizer extends LongPressGestureRecognizer {
  _WalletLongPressRecognizer({
    required super.duration,
    required this.shouldAcceptPointer,
  });

  bool Function(Offset globalPosition) shouldAcceptPointer;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (!shouldAcceptPointer(event.position)) return;
    super.addAllowedPointer(event);
  }
}

class _WalletStackLayout extends MultiChildRenderObjectWidget {
  const _WalletStackLayout({
    super.key,
    required this.collapsedY,
    required this.collapsedOrder,
    required this.frontTopY,
    required this.tuckedPeek,
    required this.gap,
    required this.selectedIndex,
    required this.progress,
    required super.children,
  });

  final List<double> collapsedY;
  final List<int> collapsedOrder;
  final double frontTopY;
  final double tuckedPeek;
  final double gap;
  final int? selectedIndex;
  final double progress;

  @override
  _RenderWalletStack createRenderObject(BuildContext context) =>
      _RenderWalletStack(
        collapsedY: collapsedY,
        collapsedOrder: collapsedOrder,
        frontTopY: frontTopY,
        tuckedPeek: tuckedPeek,
        gap: gap,
        selectedIndex: selectedIndex,
        progress: progress,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderWalletStack renderObject,
  ) {
    renderObject
      ..collapsedY = collapsedY
      ..collapsedOrder = collapsedOrder
      ..frontTopY = frontTopY
      ..tuckedPeek = tuckedPeek
      ..gap = gap
      ..selectedIndex = selectedIndex
      ..progress = progress;
  }
}

class _WalletParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderWalletStack extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _WalletParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _WalletParentData> {
  _RenderWalletStack({
    required this._collapsedY,
    required this._collapsedOrder,
    required this._frontTopY,
    required this._tuckedPeek,
    required this._gap,
    required this._selectedIndex,
    required this._progress,
  });

  double _cardHeight = KeyCard.faceMinHeight;
  double get cardHeight => _cardHeight;

  List<double> _collapsedY;
  List<double> get collapsedY => _collapsedY;
  set collapsedY(List<double> value) {
    if (_doubleListEquals(_collapsedY, value)) return;
    _collapsedY = value;
    markNeedsLayout();
  }

  List<int> _collapsedOrder;
  List<int> get collapsedOrder => _collapsedOrder;
  set collapsedOrder(List<int> value) {
    if (_intListEquals(_collapsedOrder, value)) return;
    _collapsedOrder = value;
    markNeedsLayout();
    markNeedsPaint();
  }

  double _frontTopY;
  double get frontTopY => _frontTopY;
  set frontTopY(double value) {
    if (_frontTopY == value) return;
    _frontTopY = value;
    markNeedsLayout();
  }

  double _tuckedPeek;
  double get tuckedPeek => _tuckedPeek;
  set tuckedPeek(double value) {
    if (_tuckedPeek == value) return;
    _tuckedPeek = value;
    markNeedsLayout();
  }

  double _gap;
  double get gap => _gap;
  set gap(double value) {
    if (_gap == value) return;
    _gap = value;
    markNeedsLayout();
  }

  int? _selectedIndex;
  int? get selectedIndex => _selectedIndex;
  set selectedIndex(int? value) {
    if (_selectedIndex == value) return;
    _selectedIndex = value;
    markNeedsLayout();
    markNeedsPaint();
  }

  double _progress;
  double get progress => _progress;
  set progress(double value) {
    if (_progress == value) return;
    _progress = value;
    markNeedsLayout();
    markNeedsPaint();
  }

  static bool _doubleListEquals(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _intListEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _WalletParentData) {
      child.parentData = _WalletParentData();
    }
  }

  List<RenderBox> _childrenList() {
    final list = <RenderBox>[];
    var child = firstChild;
    while (child != null) {
      list.add(child);
      child = childAfter(child);
    }
    return list;
  }

  List<int> _validOrder(int length) {
    if (_collapsedOrder.length == length) return _collapsedOrder;
    return [for (var i = 0; i < length; i++) i];
  }

  List<RenderBox> _paintOrder() {
    final list = _childrenList();
    final order = _validOrder(list.length);
    final s = _selectedIndex;
    if (s == null || s < 0 || s >= list.length || _progress <= .001) {
      return [for (final i in order) list[i]];
    }
    return [
      for (final i in order)
        if (i != s) list[i],
      list[s],
    ];
  }

  @override
  void performLayout() {
    final list = _childrenList();
    final width = constraints.maxWidth;
    if (list.isEmpty) {
      size = Size(width, 0);
      return;
    }

    final childConstraints = BoxConstraints.tightFor(width: width);
    for (final child in list) {
      child.layout(childConstraints, parentUsesSize: true);
    }

    final collapsedY = _collapsedY.length == list.length
        ? _collapsedY
        : List<double>.filled(list.length, 0);
    final order = _validOrder(list.length);
    final s = _selectedIndex;

    if (s == null || s < 0 || s >= list.length) {
      var maxCardHeight = 0.0;
      for (var i = 0; i < list.length; i++) {
        (list[i].parentData! as _WalletParentData).offset = Offset(
          0,
          collapsedY[i],
        );
        maxCardHeight = math.max(maxCardHeight, list[i].size.height);
      }
      _cardHeight = maxCardHeight;
      size = Size(width, _frontTopY + maxCardHeight);
      return;
    }

    final collapsedBaseHeight = order.isNotEmpty
        ? list[order.last].size.height
        : list.last.size.height;
    final collapsedTotal = _frontTopY + collapsedBaseHeight;

    final expandedY = List<double>.filled(list.length, 0);
    expandedY[s] = 0;
    var cursor = list[s].size.height + _gap;
    var expandedTotal = list[s].size.height;
    for (final i in order) {
      if (i == s) continue;
      expandedY[i] = cursor;
      expandedTotal = math.max(expandedTotal, cursor + list[i].size.height);
      cursor += _tuckedPeek;
    }

    var maxBottom = 0.0;
    for (var i = 0; i < list.length; i++) {
      final y = lerpDouble(collapsedY[i], expandedY[i], _progress)!;
      (list[i].parentData! as _WalletParentData).offset = Offset(0, y);
      maxBottom = math.max(maxBottom, y + list[i].size.height);
    }

    final interpolated = lerpDouble(
      collapsedTotal,
      expandedTotal,
      _progress.clamp(0.0, 1.0),
    )!;
    size = Size(width, math.max(interpolated, maxBottom));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in _paintOrder()) {
      final data = child.parentData! as _WalletParentData;
      context.paintChild(child, offset + data.offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final order = _paintOrder();
    for (var i = order.length - 1; i >= 0; i--) {
      final child = order[i];
      final data = child.parentData! as _WalletParentData;
      final isHit = result.addWithPaintOffset(
        offset: data.offset,
        position: position,
        hitTest: (result, transformed) =>
            child.hitTest(result, position: transformed),
      );
      if (isHit) return true;
    }
    return false;
  }
}
