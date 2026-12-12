import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/models.dart';
import 'key_detect.dart';
import 'providers_table.dart';

class KeyProfile {
  const KeyProfile({
    required this.id,
    required this.name,
    required this.provider,
    required this.baseUrl,
    required this.createdAt,
    this.keys = const [],
    this.keyIds = const [],
    this.activeKeyIndex = 0,
    this.models = const [],
    this.siteUrl,
    this.note,
  });

  final String id, name, provider, baseUrl;
  final String? siteUrl, note;
  Uri? get rechargeUri {
    final fallback = defaultKeySite(provider, baseUrl);
    return keyEndpoint(siteUrl ?? '') ?? (fallback == null ? null : keyEndpoint(fallback));
  }
  final List<String> keys, keyIds, models;
  String keyIdAt(int index) => index < keyIds.length ? keyIds[index] : '$id-$index';
  final int activeKeyIndex;
  final DateTime createdAt;

  String? get activeKey => keys.isEmpty ? null : keys[activeKeyIndex.clamp(0, keys.length - 1)];
  String get platform => keyPlatforms[provider]?.name ?? '第三方';
  bool get deepSeek => baseUrl == keyPlatforms['deepseek']!.baseUrl;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'provider': provider,
    'baseUrl': baseUrl,
    'keys': keys,
    'keyIds': [for (var i = 0; i < keys.length; i++) keyIdAt(i)],
    'activeKeyIndex': activeKeyIndex,
    'models': models,
    'siteUrl': siteUrl,
    'note': note,
    'createdAt': createdAt.millisecondsSinceEpoch,
  };

  factory KeyProfile.fromJson(Map<String, dynamic> json) => KeyProfile(
    id: json['id'] as String,
    name: json['name'] as String,
    provider: json['provider'] as String,
    baseUrl: json['baseUrl'] as String,
    keys: List<String>.from(json['keys'] as List? ?? const []),
    keyIds: List<String>.from(json['keyIds'] as List? ?? const []),
    activeKeyIndex: json['activeKeyIndex'] as int? ?? 0,
    models: List<String>.from(json['models'] as List? ?? const []),
    siteUrl: json['siteUrl'] as String? ?? defaultKeySite(json['provider'] as String, json['baseUrl'] as String),
    note: json['note'] as String?,
    createdAt: DateTime.fromMillisecondsSinceEpoch(json['createdAt'] as int? ?? 0),
  );

  KeyProfile edit(Map<String, Object?> changes) => KeyProfile.fromJson({...toJson(), ...changes});
}

String? defaultKeySite(String provider, String base) {
  final platform = keyPlatforms[provider];
  return platform?.baseUrl == base ? platform?.rechargeUrl : keyEndpoint(base)?.origin;
}

typedef KeyProfiles = ({List<KeyProfile> profiles, String? active});
typedef KeyImport = ({KeyProfile profile, KeyProfile? before, String? activeBefore});

const emptyKeyProfiles = (profiles: <KeyProfile>[], active: null);
const _legacyKey = 'deepseek_api_key';
const _profilesKey = 'key_profiles_v1';
const _storage = FlutterSecureStorage();

KeyProfiles migrateKey(String? key) => key == null || key.trim().isEmpty
    ? emptyKeyProfiles
    : (
        profiles: [
          KeyProfile(
            id: 'deepseek',
            name: 'DeepSeek',
            provider: 'deepseek',
            baseUrl: keyPlatforms['deepseek']!.baseUrl,
            siteUrl: keyPlatforms['deepseek']!.rechargeUrl,
            keys: [key.trim()],
            createdAt: DateTime.now(),
          ),
        ],
        active: 'deepseek',
      );

Future<void> writeKeyProfiles(KeyProfiles data) => _storage.write(
  key: _profilesKey,
  value: jsonEncode({'profiles': data.profiles.map((p) => p.toJson()).toList(), 'active': data.active}),
);

Future<KeyProfiles> readKeyProfiles([FlutterSecureStorage storage = _storage]) async {
  try {
    final stored = await storage.read(key: _profilesKey);
    if (stored != null) {
      final data = jsonDecode(stored) as Map;
      return (
        profiles: [for (final j in data['profiles'] as List) KeyProfile.fromJson(Map<String, dynamic>.from(j as Map))],
        active: data['active'] as String?,
      );
    }
    final migrated = migrateKey(await storage.read(key: _legacyKey));
    if (migrated.active != null) {
      try {
        await storage.write(
          key: _profilesKey,
          value: jsonEncode({'profiles': migrated.profiles.map((p) => p.toJson()).toList(), 'active': migrated.active}),
        );
        await storage.delete(key: _legacyKey);
      } catch (_) {
        // Keep the migrated profile usable even if secure storage is temporarily unavailable.
      }
    }
    return migrated;
  } catch (_) {
    return emptyKeyProfiles;
  }
}

/// Compatibility override for existing callers and tests.
final initialKeyProvider = Provider<String?>((ref) => null);
final initialKeyProfilesProvider = Provider<KeyProfiles>((ref) => migrateKey(ref.watch(initialKeyProvider)));
final keyProfilesWriterProvider = Provider<Future<void> Function(KeyProfiles)>((ref) => writeKeyProfiles);

final activeKeyProfileProvider = Provider<KeyProfile?>((ref) {
  final data = ref.watch(keyProfilesProvider);
  return data.profiles.where((p) => p.id == data.active && p.baseUrl.isNotEmpty).firstOrNull;
});

class KeyProfilesNotifier extends Notifier<KeyProfiles> {
  Future<void>? _pending;

  @override
  KeyProfiles build() => ref.watch(initialKeyProfilesProvider);

  Future<T> change<T>(FutureOr<(KeyProfiles, T)> Function(KeyProfiles) edit) {
    Future<T> run() async {
      final (next, result) = await edit(state);
      if (next != state) {
        await ref.read(keyProfilesWriterProvider)(next);
        if (ref.mounted) state = next;
      }
      return result;
    }
    final prev = _pending;
    final task = prev == null ? run() : prev.then((_) => run());
    late final Future<void> tail;
    tail = task.then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(() {
      if (identical(_pending, tail)) _pending = null;
    });
    _pending = tail;
    return task;
  }

  Future<void> use(String? id) => change((data) {
    if (id != null && !data.profiles.any((p) => p.id == id && p.activeKey != null && p.baseUrl.isNotEmpty)) {
      throw const FormatException('这份配置还没有可用的钥匙');
    }
    return ((profiles: data.profiles, active: id), null);
  });

  Future<void> selectKey(String profileId, String keyId) => change((data) {
    final profile = data.profiles.where((p) => p.id == profileId).firstOrNull;
    if (profile == null) return (data, null);
    final index = List.generate(profile.keys.length, profile.keyIdAt).indexOf(keyId);
    if (index < 0 || index == profile.activeKeyIndex) return (data, null);
    return (
      (
        profiles: [
          for (final p in data.profiles) p.id == profileId ? p.edit({'activeKeyIndex': index}) : p,
        ],
        active: data.active,
      ),
      null,
    );
  });

  Future<void> put(KeyProfile profile) => change(
    (data) => (
      (
        profiles: [
          for (final item in data.profiles) item.id == profile.id ? profile : item,
          if (!data.profiles.any((p) => p.id == profile.id)) profile,
        ],
        active: data.active ?? (profile.activeKey == null || profile.baseUrl.isEmpty ? null : profile.id),
      ),
      null,
    ),
  );

  Future<void> remove(String id) => change((data) {
    final profiles = data.profiles.where((p) => p.id != id).toList();
    return (
      (
        profiles: profiles,
        active: data.active == id
            ? profiles.where((p) => p.activeKey != null && p.baseUrl.isNotEmpty).firstOrNull?.id
            : data.active,
      ),
      null,
    );
  });

  Future<KeyImport> importKey(
    DetectedKey detected, {
    String? profileId,
    Future<void> Function(KeyImport)? beforeWrite,
  }) => change((data) async {
    final provider = detected.provider;
    final base = detected.baseUrl;
    if (detected.webCredential) throw const FormatException(webCredentialHint);
    final before = data.profiles
        .where(
          (p) => profileId != null
              ? p.id == profileId
              : base != null
              ? p.baseUrl == base
              : p.keys.contains(detected.key),
        )
        .firstOrNull;
    var old =
        before ??
        KeyProfile(
          id: newId(),
          name: detected.name ?? '待识别的钥匙',
          provider: provider ?? 'unidentified',
          baseUrl: base ?? '',
          siteUrl: detected.siteUrl ?? defaultKeySite(provider ?? '', base ?? ''),
          createdAt: DateTime.now(),
        );
    if (old.baseUrl.isEmpty && base != null) {
      old = old.edit({
        'baseUrl': base,
        'provider': provider ?? 'compatible',
        'siteUrl': old.siteUrl ?? detected.siteUrl ?? defaultKeySite(provider ?? '', base),
      });
    }
    final profile = old.keys.contains(detected.key)
        ? old
        : old.edit({
            'keys': [...old.keys, detected.key],
            'keyIds': [for (var i = 0; i < old.keys.length; i++) old.keyIdAt(i), newId()],
          });
    final next = (
      profiles: [for (final p in data.profiles) p.id == profile.id ? profile : p, if (before == null) profile],
      active: data.active ?? (profile.baseUrl.isEmpty ? null : profile.id),
    );
    final result = (profile: profile, before: before, activeBefore: data.active);
    if (before?.keys.contains(detected.key) != true) await beforeWrite?.call(result);
    return (next, result);
  });

  Future<void> removeKey(String profileId, String keyId, {bool removeEmpty = false, String? restoreActive}) => change((
    data,
  ) {
    final profile = data.profiles.where((p) => p.id == profileId).firstOrNull;
    if (profile == null) return (data, null);
    final ids = [for (var i = 0; i < profile.keys.length; i++) profile.keyIdAt(i)];
    final removed = ids.indexOf(keyId);
    if (removed < 0) return (data, null);
    final keys = [...profile.keys]..removeAt(removed);
    ids.removeAt(removed);
    final drop = removeEmpty && keys.isEmpty;
    final index = (profile.activeKeyIndex - (removed < profile.activeKeyIndex ? 1 : 0)).clamp(
      0,
      keys.isEmpty ? 0 : keys.length - 1,
    );
    final profiles = [
      for (final p in data.profiles)
        if (p.id != profileId) p else if (!drop) p.edit({'keys': keys, 'keyIds': ids, 'activeKeyIndex': index}),
    ];
    final active = data.active == profileId && keys.isEmpty
        ? profiles.where((p) => p.id == restoreActive && p.activeKey != null && p.baseUrl.isNotEmpty).firstOrNull?.id ??
              profiles.where((p) => p.activeKey != null && p.baseUrl.isNotEmpty).firstOrNull?.id
        : data.active;
    return ((profiles: profiles, active: active), null);
  });

  Future<int?> rotate(String id, String expected, String replacementId, String baseUrl) => change((data) {
    final profile = data.profiles.where((p) => p.id == id).firstOrNull;
    if (profile == null || profile.activeKey != expected || profile.baseUrl != baseUrl) return (data, null);
    final next = List.generate(profile.keys.length, profile.keyIdAt).indexOf(replacementId);
    if (next < 0) return (data, null);
    return (
      (
        profiles: [
          for (final p in data.profiles) p.id == id ? p.edit({'activeKeyIndex': next}) : p,
        ],
        active: data.active,
      ),
      next,
    );
  });
}

final keyProfilesProvider = NotifierProvider<KeyProfilesNotifier, KeyProfiles>(KeyProfilesNotifier.new);
