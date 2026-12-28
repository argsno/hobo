import 'package:flutter_test/flutter_test.dart';
import 'package:hobo/data/text_diff.dart';

String _applyOld(List<TextDiffRun> runs) =>
    runs.where((r) => !r.isInsert).map((r) => r.text).join();

String _applyNew(List<TextDiffRun> runs) =>
    runs.where((r) => !r.isDelete).map((r) => r.text).join();

void main() {
  group('diffText', () {
    test('相同或空文本', () {
      expect(diffText('', ''), isEmpty);
      final same = diffText('一样的正文', '一样的正文');
      expect(same.length, 1);
      expect(same.single.op, TextDiffOp.equal);
      expect(same.single.text, '一样的正文');

      final added = diffText('', '新增全文');
      expect(added.length, 1);
      expect(added.single.op, TextDiffOp.insert);

      final removed = diffText('全部删除', '');
      expect(removed.length, 1);
      expect(removed.single.op, TextDiffOp.delete);
    });

    test('中间局部替换：前后缀并入 equal，删增分开', () {
      final runs = diffText('abcdef', 'abXYZdef');
      // 公共前后缀 "ab" / "def" 不参与编辑，中间只删掉 c、插入 XYZ。
      expect(
        runs.map((r) => '${r.op.name}:${r.text}').toList(),
        ['equal:ab', 'delete:c', 'insert:XYZ', 'equal:def'],
      );
      expect(_applyOld(runs), 'abcdef');
      expect(_applyNew(runs), 'abXYZdef');
    });

    test('中文多段修改也能无损还原两版文本', () {
      const oldText = '张三今天去了北京，天气很好，还拍了几张照片。';
      const newText = '张三明天去了上海，天气不错，还拍了很多照片，准备发微博。';
      final runs = diffText(oldText, newText);
      expect(_applyOld(runs), oldText);
      expect(_applyNew(runs), newText);
      expect(runs.any((r) => r.isDelete), isTrue);
      expect(runs.any((r) => r.isInsert), isTrue);
      expect(runs.any((r) => r.isEqual), isTrue);
      // 相邻同类型片段应已合并，不会出现连续两个 delete 或两个 insert。
      for (var i = 1; i < runs.length; i++) {
        expect(runs[i].op == runs[i - 1].op, isFalse, reason: '相邻同类片段应合并');
      }
    });

    test('整段重写退化为整段删除 + 整段新增', () {
      final oldText = '甲' * 2100;
      final newText = '乙' * 2100;
      final runs = diffText(oldText, newText);
      expect(runs.length, 2);
      expect(runs[0].op, TextDiffOp.delete);
      expect(runs[0].text.length, 2100);
      expect(runs[1].op, TextDiffOp.insert);
      expect(runs[1].text.length, 2100);
      expect(_applyOld(runs), oldText);
      expect(_applyNew(runs), newText);
    });

    test('尾部追加内容', () {
      final runs = diffText('今天去了公园', '今天去了公园散步');
      expect(runs.map((r) => '${r.op.name}:${r.text}').toList(), [
        'equal:今天去了公园',
        'insert:散步',
      ]);
    });
  });
}
