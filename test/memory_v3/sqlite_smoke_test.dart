import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('sqlite3 + fts5 可用', () {
    final db = sqlite3.openInMemory();
    db.execute("CREATE VIRTUAL TABLE t USING fts5(terms, tokenize='unicode61')");
    db.execute("INSERT INTO t(terms) VALUES ('成都 都读 读研')");
    final rows = db.select("SELECT bm25(t) AS s FROM t WHERE t MATCH '成都'");
    expect(rows.length, 1);
    db.close();
  });
}
