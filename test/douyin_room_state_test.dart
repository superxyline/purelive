import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pure_live/core/site/douyin_site.dart';

const _bs = '\\';

/// 把 JSON 文本转成页面脚本里的 JS 字符串字面量内容（反斜杠、双引号、换行转义）。
String _esc(String s) => s.replaceAll(_bs, '$_bs$_bs').replaceAll('"', '$_bs"').replaceAll('\n', '${_bs}n');

/// 现行房间页（2026-12 实测）把状态数据放在 self.__pace_f.push([1,"…"]) 的脚本字符串里。
const _chunkHead =
    r'<script>self.__pace_f.push([1,"2:[\"$\",\"$L3\",null,{\"odin\":{\"user_unique_id\":\"99\"},\"initialState\":';
const _chunkTail = '"])</script><div>tail}]</div>';

void main() {
  group('DouyinSite.extractRoomStateFromHtml', () {
    test('reads initialState out of the streamed __pace_f script string', () {
      const title = 'a {b} "c" 中';
      final room =
          '{"roomStore":{"roomInfo":{"room":{"id_str":"123","status":2,"title":${jsonEncode(title)},'
          '"stream_url":{"flv_pull_url":{"FULL_HD":"https://x/y.flv?k={1}"}}}}},'
          '"userStore":{"odin":{"user_unique_id":"42"}}}';

      final state = DouyinSite.extractRoomStateFromHtml('<html>$_chunkHead${_esc(room)}$_chunkTail</html>');

      expect(state, isNotNull);
      // 取的是 initialState，不是同级的 odin
      expect(state!['userStore']['odin']['user_unique_id'], '42');
      final roomInfo = state['roomStore']['roomInfo']['room'] as Map;
      expect(roomInfo['status'], 2);
      expect(roomInfo['title'], title);
      expect(roomInfo['stream_url']['flv_pull_url']['FULL_HD'], 'https://x/y.flv?k={1}');
    });

    test('returns null for the captcha middle page and empty input', () {
      expect(DouyinSite.extractRoomStateFromHtml('<html><title>验证码中间页</title></html>'), isNull);
      expect(DouyinSite.extractRoomStateFromHtml(''), isNull);
    });

    test('skips a chunk that is not decodable and uses the next one', () {
      const room = '{"roomStore":{"roomInfo":{"room":{"id_str":"7"}}},"userStore":{"odin":{"user_unique_id":"42"}}}';
      final broken = '$_chunkHead{\\"initialState\\":{\\"appStore\\":{$_chunkTail';

      final state = DouyinSite.extractRoomStateFromHtml('$broken$_chunkHead${_esc(room)}$_chunkTail');

      expect(state?['roomStore']['roomInfo']['room']['id_str'], '7');
    });

    test('still reads the legacy escaped {"state":{"appStore":...} payload', () {
      const inner =
          '{"state":{"appStore":{"needInital":true},"roomStore":{"roomInfo":{"room":{"id_str":"7"}}}}}';
      final escaped = inner.replaceAll('"', '$_bs"');

      // 旧形态结尾是 `]` 加字面量 \n
      final literal = DouyinSite.extractRoomStateFromHtml('x$escaped]${_bs}n');
      expect(literal?['roomStore']['roomInfo']['room']['id_str'], '7');
      expect(literal?['appStore']['needInital'], isTrue);

      // 结尾是 `]` 加真实换行的也认
      final newline = DouyinSite.extractRoomStateFromHtml('x$escaped]\n');
      expect(newline?['roomStore']['roomInfo']['room']['id_str'], '7');
    });
  });
}
