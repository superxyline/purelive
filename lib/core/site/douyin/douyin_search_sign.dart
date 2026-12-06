// SPDX-License-Identifier: Apache-2.0
// Portions Copyright (c) Evil0ctal.
//
// Dart port, modified on 2026-12-04, of the Apache-2.0 implementation:
// https://github.com/Evil0ctal/Douyin_TikTok_Download_API
// Commit: e02c0f3f5c0cf70b2677498f09623e512a496c6a
// Sources: src/dtk/signing/native/abogus.py and sm3.py.
// Implements bdms.js 1.0.1.19-fix.01. Full license text is below.

import 'dart:convert';
import 'dart:math';

/// 抖音搜索 HTTP API 专用签名，不初始化脚本引擎，也不影响取流和弹幕签名。
class DouyinSearchSign {
  DouyinSearchSign._();

  /// 与当前 Core 参数和 Windows UA 对齐的默认屏幕信息；可由调用方覆盖。
  static const defaultBrowserInfo =
      '1920|1080|1920|1080|1920|1080|1920|1080|Win32';
  static const _epochMs = 1721836800000;
  static const _s3 =
      'ckdp1h4ZKsUB80/Mfvw36XIgR25+WQAlEi7NLboqYTOPuzmFjJnryx9HVGDaStCe';
  static const _s4 =
      'Dkdpgh2ZmsQB80/MfvV36XI1R45-WUAlEixNLwoqYTOPuzKFjJnry79HbGcaStCe';
  static const _fieldOrder = [
    34,
    44,
    56,
    61,
    73,
    29,
    70,
    45,
    35,
    49,
    38,
    66,
    51,
    68,
    28,
    48,
    64,
    47,
    30,
    71,
    26,
    55,
    31,
    69,
    59,
    40,
    62,
    63,
    27,
    72,
    41,
    74,
    57,
    52,
    42,
    39,
    33,
    67,
    53,
    43,
    65,
    46,
    36,
    24,
    60,
    32,
    79,
    80,
    84,
    85,
  ];

  /// 签名已经完成 URL 编码的原始 [query]（不含问号和 a_bogus）。
  ///
  /// query 必须包含即将发送的 msToken，且签名后不能再次解析、排序或编码。
  /// [userAgent] 必须与实际请求头一致。返回值尚未做 URL 百分号编码。
  /// [nowMs] 是毫秒时间戳；不传则读取当前时钟。
  static String sign(
    String query,
    String userAgent, {
    String browserInfo = defaultBrowserInfo,
    String body = '',
    String contentType = '',
    int? nowMs,
    int pageId = 6241,
    int aid = 6383,
  }) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    if (now < _epochMs) {
      throw ArgumentError.value(now, 'nowMs', '签名时钟早于协议纪元，请使用毫秒时间戳');
    }
    if (contentType.toLowerCase().contains('multipart/form-data')) {
      body = '';
    }
    final info = _jsBytes(browserInfo);
    final tail = _jsBytes('${(now + 3) & 0xff},');
    final fields = List<int>.filled(86, 0);
    fields[24] = 41;
    fields[26] = (now - _epochMs) ~/ (1000 * 60 * 60 * 24 * 14);
    fields[27] = 6;
    fields[28] = 3;
    fields[35] = 1;
    fields[38] = 0x21;
    fields[66] = 3;
    _writeLittleEndian(fields, 29, now, 6);
    _writeLittleEndian(fields, 44, 14, 4);
    _writeLittleEndian(fields, 60, now - 1, 6);
    _writeLittleEndian(fields, 67, pageId, 4);
    _writeLittleEndian(fields, 71, aid, 4);
    _writeLittleEndian(fields, 79, info.length, 2);
    _writeLittleEndian(fields, 84, tail.length, 2);

    final queryDigest = _digest(query);
    fields[48] = queryDigest[9];
    fields[49] = queryDigest[18];
    fields[51] = _canary(queryDigest, 11, 3, 12);
    final bodyDigest = _digest(body);
    fields[52] = bodyDigest[10];
    fields[53] = bodyDigest[19];
    fields[55] = _canary(bodyDigest, 8, 4, 9);
    final uaDigest = _sm3(
      utf8.encode(_base64(_rc4([0, 1, 14], _jsBytes(userAgent.trim())), _s3)),
    );
    fields[56] = uaDigest[11];
    fields[57] = uaDigest[21];
    fields[59] = _canary(uaDigest, 12, 5, 13);

    final random = Random.secure();
    final firstVersion = _maskPair(1, 0, random);
    var probe = (random.nextDouble() * 240).floor();
    if (probe > 109) probe += probe % 2 + 1;
    final tripwire = ((random.nextDouble() * 255).floor() & 0x4d) | 0xb2;
    final version = [
      ...firstVersion,
      ..._maskPair(1, 0, random, low: probe, high: tripwire),
    ];
    final ordered = [for (final index in _fieldOrder) fields[index]];
    var checksum = 0;
    for (final byte in [...version, ...ordered]) {
      checksum ^= byte;
    }
    final payload = [...ordered, ...info, ...tail, checksum];
    final header = _maskPair(
      3,
      82,
      random,
      high: _headerNoise(userAgent, random),
    );
    final sealed = _rc4([0xd3], [...version, ..._expandNoise(payload, random)]);
    return _base64([...header, ...sealed], _s4);
  }

  /// 保持旧搜索路径的 107 位随机字母数字 token 策略。
  static String generateMsToken([int length = 107]) {
    const characters =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    final random = Random.secure();
    return List.generate(
      length,
      (_) => characters[random.nextInt(characters.length)],
    ).join();
  }

  static void _writeLittleEndian(
    List<int> target,
    int offset,
    int value,
    int count,
  ) {
    // 避免把 48 位毫秒时间戳当作 32 位位运算输入。
    for (var index = 0; index < count; index++) {
      target[offset + index] = value % 256;
      value ~/= 256;
    }
  }

  static List<int> _jsBytes(String text) => [
    for (final unit in text.codeUnits) ...[
      if (unit > 0xff) unit >> 8,
      unit & 0xff,
    ],
  ];

  static List<int> _digest(String text) =>
      _sm3(_sm3(utf8.encode('${text}dhzx')));

  static int _canary(List<int> digest, int start, int sentinel, int fallback) {
    for (var index = start; index < digest.length; index++) {
      if (digest[index] != sentinel) return digest[index];
    }
    return fallback;
  }

  static int _headerNoise(String userAgent, Random random) {
    const bands = {
      'edg': 125,
      'huawei': 170,
      'firefox': 40,
      'chrome': 0,
      'safari': 81,
    };
    final ua = userAgent.toLowerCase();
    var base = 210;
    for (final entry in bands.entries) {
      if (ua.contains(entry.key)) {
        base = entry.value;
        break;
      }
    }
    return (base + (random.nextDouble() * 40).floor()) & 0xff;
  }

  static List<int> _maskPair(
    int first,
    int second,
    Random random, {
    int? low,
    int? high,
  }) {
    final noise = (random.nextDouble() * 65535).floor();
    final lo = (low ?? noise) & 0xff;
    final hi = (high ?? (noise >> 8)) & 0xff;
    return [
      (lo & 0xaa) | (first & 0x55),
      (lo & 0x55) | (first & 0xaa),
      (hi & 0xaa) | (second & 0x55),
      (hi & 0x55) | (second & 0xaa),
    ];
  }

  static List<int> _expandNoise(List<int> payload, Random random) {
    const noiseMasks = [0x91, 0x42, 0x2c];
    const dataMasks = [0x6e, 0xbd, 0xd3];
    final result = <int>[];
    for (var offset = 0; offset < payload.length; offset += 3) {
      if (offset + 2 >= payload.length) {
        result.add(payload[offset]);
        if (offset + 1 < payload.length && payload[offset + 1] != 0) {
          result.add(payload[offset + 1]);
        }
        continue;
      }
      final noise = (random.nextDouble() * 1000).floor() & 0xff;
      for (var index = 0; index < 3; index++) {
        result.add(
          (noise & noiseMasks[index]) |
              (payload[offset + index] & dataMasks[index]),
        );
      }
      result.add(
        (payload[offset] & noiseMasks[0]) |
            (payload[offset + 1] & noiseMasks[1]) |
            (payload[offset + 2] & noiseMasks[2]),
      );
    }
    return result;
  }

  static List<int> _rc4(List<int> key, List<int> data) {
    // SDK 变体：S 盒降序初始化，密钥调度包含乘法。
    final box = List.generate(256, (index) => 255 - index);
    var j = 0;
    for (var i = 0; i < 256; i++) {
      j = (j * box[i] + j + key[i % key.length]) & 0xff;
      final value = box[i];
      box[i] = box[j];
      box[j] = value;
    }
    var i = 0;
    j = 0;
    final result = <int>[];
    for (final byte in data) {
      i = (i + 1) & 0xff;
      j = (j + box[i]) & 0xff;
      final value = box[i];
      box[i] = box[j];
      box[j] = value;
      result.add(byte ^ box[(box[i] + box[j]) & 0xff]);
    }
    return result;
  }

  static String _base64(List<int> data, String alphabet) {
    const standard =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
    final encoded = base64Encode(data);
    return String.fromCharCodes([
      for (final unit in encoded.codeUnits)
        unit == 61
            ? unit
            : alphabet.codeUnitAt(standard.indexOf(String.fromCharCode(unit))),
    ]);
  }

  static const _mask32 = 0xffffffff;

  static int _rotateLeft(int value, int bits) {
    final shift = bits % 32;
    return ((value << shift) | (value >>> (32 - shift))) & _mask32;
  }

  static List<int> _sm3(List<int> message) {
    final padded = [...message, 0x80];
    while (padded.length % 64 != 56) {
      padded.add(0);
    }
    final bitLength = message.length * 8;
    for (var index = 7; index >= 0; index--) {
      padded.add((bitLength ~/ pow(256, index).toInt()) & 0xff);
    }
    final state = [
      0x7380166f,
      0x4914b2b9,
      0x172442d7,
      0xda8a0600,
      0xa96f30bc,
      0x163138aa,
      0xe38dee4d,
      0xb0fb0e4e,
    ];
    for (var offset = 0; offset < padded.length; offset += 64) {
      final words = List<int>.filled(68, 0);
      for (var index = 0; index < 16; index++) {
        final start = offset + index * 4;
        words[index] =
            (padded[start] << 24) |
            (padded[start + 1] << 16) |
            (padded[start + 2] << 8) |
            padded[start + 3];
      }
      for (var index = 16; index < 68; index++) {
        final value =
            words[index - 16] ^
            words[index - 9] ^
            _rotateLeft(words[index - 3], 15);
        words[index] =
            (value ^
                _rotateLeft(value, 15) ^
                _rotateLeft(value, 23) ^
                _rotateLeft(words[index - 13], 7) ^
                words[index - 6]) &
            _mask32;
      }
      var a = state[0];
      var b = state[1];
      var c = state[2];
      var d = state[3];
      var e = state[4];
      var f = state[5];
      var g = state[6];
      var h = state[7];
      for (var round = 0; round < 64; round++) {
        final constant = round < 16 ? 0x79cc4519 : 0x7a879d8a;
        final a12 = _rotateLeft(a, 12);
        final ss1 = _rotateLeft(
          (a12 + e + _rotateLeft(constant, round)) & _mask32,
          7,
        );
        final ss2 = ss1 ^ a12;
        final ff = round < 16 ? a ^ b ^ c : (a & b) | (a & c) | (b & c);
        final gg = round < 16 ? e ^ f ^ g : (e & f) | ((~e & _mask32) & g);
        final tt1 =
            (ff + d + ss2 + (words[round] ^ words[round + 4])) & _mask32;
        final tt2 = (gg + h + ss1 + words[round]) & _mask32;
        d = c;
        c = _rotateLeft(b, 9);
        b = a;
        a = tt1;
        h = g;
        g = _rotateLeft(f, 19);
        f = e;
        e = (tt2 ^ _rotateLeft(tt2, 9) ^ _rotateLeft(tt2, 17)) & _mask32;
      }
      final compressed = [a, b, c, d, e, f, g, h];
      for (var index = 0; index < state.length; index++) {
        state[index] = (state[index] ^ compressed[index]) & _mask32;
      }
    }
    return [
      for (final word in state)
        for (final shift in [24, 16, 8, 0]) (word >>> shift) & 0xff,
    ];
  }
}

/*
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright [yyyy] [name of copyright owner]

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
*/
