/// 文本差异（Myers diff），供「编辑历史」展示版本间的增删。
///
/// 只做纯文本字符级对比：中文按单字、英文按字符，最后把相邻同类型片段合并成
/// 可直接渲染的 run 列表。改动范围过大时退化成整段删除 + 整段新增，避免
/// O(D·(N+M)) 的轨迹表占用过多内存。
library;

enum TextDiffOp { equal, insert, delete }

class TextDiffRun {
  const TextDiffRun(this.op, this.text);

  final TextDiffOp op;
  final String text;

  bool get isEqual => op == TextDiffOp.equal;
  bool get isInsert => op == TextDiffOp.insert;
  bool get isDelete => op == TextDiffOp.delete;
}

/// 对比 [oldText] 与 [newText]，按旧文本到新文本的顺序返回差异片段。
///
/// - `delete`：旧版本有、新版本被删掉的内容；
/// - `insert`：新版本新增的内容；
/// - `equal`：两版相同的内容。
List<TextDiffRun> diffText(String oldText, String newText) {
  if (oldText == newText) {
    return oldText.isEmpty
        ? const <TextDiffRun>[]
        : [TextDiffRun(TextDiffOp.equal, oldText)];
  }
  if (oldText.isEmpty) return [TextDiffRun(TextDiffOp.insert, newText)];
  if (newText.isEmpty) return [TextDiffRun(TextDiffOp.delete, oldText)];

  final a = oldText.runes.toList(growable: false);
  final b = newText.runes.toList(growable: false);

  // 先裁掉公共前后缀：微博编辑大多只动中间一小段。
  final minLen = a.length < b.length ? a.length : b.length;
  var prefix = 0;
  while (prefix < minLen && a[prefix] == b[prefix]) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < minLen - prefix &&
      a[a.length - 1 - suffix] == b[b.length - 1 - suffix]) {
    suffix++;
  }

  final midA = a.sublist(prefix, a.length - suffix);
  final midB = b.sublist(prefix, b.length - suffix);

  final runs = <TextDiffRun>[];
  void add(TextDiffOp op, String text) {
    if (text.isEmpty) return;
    if (runs.isNotEmpty && runs.last.op == op) {
      runs[runs.length - 1] = TextDiffRun(op, runs.last.text + text);
    } else {
      runs.add(TextDiffRun(op, text));
    }
  }

  if (prefix > 0) add(TextDiffOp.equal, String.fromCharCodes(a.sublist(0, prefix)));
  for (final run in _diffMid(midA, midB)) {
    add(run.op, run.text);
  }
  if (suffix > 0) {
    add(
      TextDiffOp.equal,
      String.fromCharCodes(a.sublist(a.length - suffix)),
    );
  }
  return runs;
}

/// 对裁掉公共前后缀后的中间段跑 Myers 最短编辑脚本。
List<TextDiffRun> _diffMid(List<int> a, List<int> b) {
  final n = a.length;
  final m = b.length;
  String textOf(List<int> list) => String.fromCharCodes(list);
  if (n == 0) {
    return m == 0 ? const <TextDiffRun>[] : [TextDiffRun(TextDiffOp.insert, textOf(b))];
  }
  if (m == 0) return [TextDiffRun(TextDiffOp.delete, textOf(a))];
  // 整段重写就不做精细对比了。
  if (n + m > 4000) {
    return [
      TextDiffRun(TextDiffOp.delete, textOf(a)),
      TextDiffRun(TextDiffOp.insert, textOf(b)),
    ];
  }

  final max = n + m;
  final offset = max + 1;
  final v = List<int>.filled(2 * max + 3, 0);
  final trace = <List<int>>[];
  final maxD = 500;
  var found = false;
  var d = 0;
  for (; d <= max && d <= maxD && !found; d++) {
    trace.add(List<int>.of(v));
    for (var k = -d; k <= d; k += 2) {
      int x;
      if (k == -d || (k != d && v[k - 1 + offset] < v[k + 1 + offset])) {
        x = v[k + 1 + offset];
      } else {
        x = v[k - 1 + offset] + 1;
      }
      var y = x - k;
      while (x < n && y < m && a[x] == b[y]) {
        x++;
        y++;
      }
      v[k + offset] = x;
      if (x >= n && y >= m) {
        found = true;
        break;
      }
    }
  }
  if (!found) {
    // 改动太碎/太大：退化成整段替换。
    return [
      TextDiffRun(TextDiffOp.delete, textOf(a)),
      TextDiffRun(TextDiffOp.insert, textOf(b)),
    ];
  }

  final rev = <TextDiffRun>[];
  var x = n;
  var y = m;
  for (var round = trace.length - 1; round >= 0; round--) {
    final vv = trace[round];
    final k = x - y;
    int prevK;
    if (k == -round || (k != round && vv[k - 1 + offset] < vv[k + 1 + offset])) {
      prevK = k + 1;
    } else {
      prevK = k - 1;
    }
    final prevX = vv[prevK + offset];
    final prevY = prevX - prevK;
    while (x > prevX && y > prevY) {
      rev.add(TextDiffRun(TextDiffOp.equal, String.fromCharCode(a[x - 1])));
      x--;
      y--;
    }
    if (round > 0) {
      if (x == prevX) {
        rev.add(TextDiffRun(TextDiffOp.insert, String.fromCharCode(b[y - 1])));
        y--;
      } else {
        rev.add(TextDiffRun(TextDiffOp.delete, String.fromCharCode(a[x - 1])));
        x--;
      }
    }
  }

  // 回溯得到的是逆序，翻回来并把相邻同类片段合并。
  final out = <TextDiffRun>[];
  for (final run in rev.reversed) {
    if (out.isNotEmpty && out.last.op == run.op) {
      out[out.length - 1] = TextDiffRun(run.op, out.last.text + run.text);
    } else {
      out.add(run);
    }
  }
  return out;
}
