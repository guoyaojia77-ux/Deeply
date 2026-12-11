import '../core/shield_vault.dart';

String _memorySpec(bool allowGlobalMemory) =>
    ShieldVault.text(allowGlobalMemory ? 'action_memory_global' : 'action_memory_chat');

String actionCardsPrompt({required bool allowGlobalMemory}) =>
    ShieldVault.text('action_cards_frame')
        .replaceAll('{memory_spec}', _memorySpec(allowGlobalMemory))
        .replaceAll('{knowledge}', ShieldVault.text('action_kb'))
        .replaceAll('{character}', ShieldVault.text('action_character'))
        .replaceAll(
          '{extra}',
          [
            for (final key in ['action_settings', 'action_theme', 'action_chat', 'action_persona', 'action_key'])
              ShieldVault.text(key),
          ].join('\n'),
        );

List<String> actionCardHints(Set<String> domains, {required bool allowGlobalMemory}) {
  // The skill and plugin specifications and their shared rules live in the frame.
  final frameLines = ShieldVault.text('action_cards_frame').split('\n');
  final skillOrPlugin = domains.contains('skill') || domains.contains('plugin');
  final importCard = skillOrPlugin || domains.contains('character');
  return [
    for (final domain in domains)
      switch (domain) {
        'memory' => 'deeply-memory：${_memorySpec(allowGlobalMemory)}',
        'skill' || 'plugin' => frameLines.firstWhere((line) => line.startsWith('deeply-$domain：'), orElse: () => ''),
        _ => ShieldVault.text('action_$domain'),
      },
    for (final line in frameLines)
      if ((skillOrPlugin &&
              (line.startsWith('技能和插件的开关') || line.startsWith('用户说「关了」') || line.startsWith('例：'))) ||
          (importCard && (line.startsWith('用户要写插件') || line.startsWith('插件要有'))))
        line,
  ];
}
