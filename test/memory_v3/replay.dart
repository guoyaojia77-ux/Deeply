import 'package:flutter_test/flutter_test.dart';
import 'package:pocket_tavern/kernel/builtin/memory_store.dart';
import 'package:pocket_tavern/kernel/kernel.dart';
import 'package:pocket_tavern/memory/v3/store.dart';
import 'package:sqlite3/sqlite3.dart';

import 'replay_driver.dart';

void main() => registerReplay(
  version: 'v3',
  setup: (prefs, chat, character, source) async {
    final memory = SqliteMemoryStore(sqlite3.openInMemory());
    addTearDown(memory.close);
    final container = replayContainer(
      prefs,
      chat,
      character,
      source,
      extra: [nativeMemoryStoreProvider.overrideWith((_) async => memory)],
    );
    container.read(kernelProvider);
    await container.read(nativeMemoryStoreProvider.future);
    await Future<void>.delayed(Duration.zero);
    return container;
  },
);
