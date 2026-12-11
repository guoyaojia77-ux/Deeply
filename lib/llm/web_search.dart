import '../core/shield_vault.dart';
import '../prompts/context_blocks.dart';
import 'model_source.dart';

class WebToolEvent {
  const WebToolEvent({required this.step, required this.call, required this.started});

  final int step;
  final Map<String, dynamic> call;
  final bool started;

  static WebToolEvent? fromJson(Map<String, dynamic> json) {
    final type = json['type'];
    if (type != 'call_started' && type != 'call_completed') return null;
    final step = json['step'];
    final call = json['call'];
    if (step is! int || call is! Map<String, dynamic>) return null;
    return WebToolEvent(step: step, call: call, started: type == 'call_started');
  }
}

class WebSearchProgress {
  final _active = <(int, Object?), String>{};
  final _completed = <Map<String, dynamic>>[];

  String? get query => _active.isEmpty ? null : _active.values.last;
  WebSources get sources => WebSources.fromCalls(_completed);

  void apply(WebToolEvent event) {
    final call = event.call;
    final key = (event.step, call['index'] ?? call['id']);
    if (event.started) {
      final action = call['action'] as Map?;
      final queries = action?['queries'] as List?;
      final target = queries != null && queries.isNotEmpty ? queries.first : action?['url'];
      _active[key] = target is String ? target : '';
    } else {
      _active.remove(key);
      if (call['status'] == 'completed') _completed.add(call);
    }
  }
}

class WebSource {
  const WebSource(this.url, this.title, this.site);

  final Uri url;
  final String title;
  final String site;
}

class WebSources {
  const WebSources(this.items, {required this.searched});

  final List<WebSource> items;
  final bool searched;

  factory WebSources.fromSteps(List<dynamic>? steps) => WebSources.fromCalls([
    for (final step in steps ?? const [])
      if (step is Map && step['calls'] is List) ...(step['calls'] as List).whereType<Map<String, dynamic>>(),
  ]);

  factory WebSources.fromCalls(Iterable<Map<String, dynamic>> calls) {
    final byUrl = <Uri, WebSource>{};
    var searched = false;

    void add(Map source) {
      final url = Uri.tryParse(source['url']?.toString() ?? '');
      if (url == null || !['http', 'https'].contains(url.scheme) || url.host.isEmpty) return;
      final site = source['site_name'] as String? ?? '';
      byUrl.putIfAbsent(url, () => WebSource(url, source['title'] as String? ?? '', site.isEmpty ? url.host : site));
    }

    for (final call in calls) {
      if (call['status'] != 'completed') continue;
      if (call['type'] == 'deepseek_web_search') searched = true;
      if (call['sources'] case final List sources) {
        searched = true;
        for (final source in sources.whereType<Map>()) {
          add(source);
        }
      }
      if (call['page'] case final Map page) add(page);
    }
    return WebSources(byUrl.values.toList(), searched: searched);
  }
}

String todayContext(DateTime now) {
  const week = ['一', '二', '三', '四', '五', '六', '日'];
  return ShieldVault.text('action_today')
      .replaceAll('{year}', '${now.year}')
      .replaceAll('{month}', '${now.month}')
      .replaceAll('{day}', '${now.day}')
      .replaceAll('{weekday}', week[now.weekday - 1]);
}

/// 把今天的日期放到最后一轮。
List<LlmMessage> withToday(List<LlmMessage> prompt, DateTime now) {
  return withTurnSupplement(prompt, [todayContext(now)]);
}
