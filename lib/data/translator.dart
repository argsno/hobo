/// 微博与评论一键翻译器（无自建中转服务器）。
///
/// 策略：
/// 1. 优先命中内存缓存（按 `targetLang + sha256(text)`）；
/// 2. 若用户在设置里配置了 OpenAI 兼容或 DeepL 端点，直连用户指定端点；
/// 3. 否则先尝试微博网页自带翻译接口；
/// 4. 全部不可用时返回清晰错误提示，由界面提供「复制原文 / 打开系统翻译」兜底。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import 'api.dart';
import 'repo.dart';
import 'settings.dart';

class Translator {
  Translator._();

  static final Map<String, String> _cache = {};
  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 20),
      validateStatus: (_) => true,
    ),
  );

  static String cacheKey(String text, String targetLang) {
    final digest = sha256.convert(utf8.encode('$targetLang\n${text.trim()}')).toString();
    return digest;
  }

  static String? cached(String text, String targetLang) =>
      _cache[cacheKey(text, targetLang)];

  static void clearCache() => _cache.clear();

  /// 构建 OpenAI 兼容聊天补全请求体（纯函数，供单测校验）。
  static Map<String, dynamic> buildOpenAiPayload({
    required String text,
    required String targetLang,
    String model = 'gpt-4o-mini',
  }) => {
    'model': model.trim().isEmpty ? 'gpt-4o-mini' : model.trim(),
    'temperature': 0.1,
    'messages': [
      {
        'role': 'system',
        'content':
            'Translate the following social media post into $targetLang. Keep @mentions, #hashtags#, and URLs intact. Output only the translation.',
      },
      {'role': 'user', 'content': text},
    ],
  };

  static Future<String> translate(
    String text, {
    required Repo repo,
    required Settings settings,
    String? targetLangOverride,
  }) async {
    final clean = text.trim();
    if (clean.isEmpty) return '';
    final target = (targetLangOverride ?? settings.translateTargetLang).trim();
    final key = cacheKey(clean, target);
    final hit = _cache[key];
    if (hit != null && hit.isNotEmpty) return hit;

    final endpoint = settings.translateEndpoint.trim();
    if (endpoint.isNotEmpty) {
      final result = await _callCustomEndpoint(
        endpoint: endpoint,
        apiKey: settings.translateApiKey.trim(),
        model: settings.translateModel.trim(),
        text: clean,
        targetLang: target,
      );
      _cache[key] = result;
      return result;
    }

    final result = await repo.translateWithWeibo(clean, targetLang: target);
    _cache[key] = result;
    return result;
  }

  static Future<String> _callCustomEndpoint({
    required String endpoint,
    required String apiKey,
    required String model,
    required String text,
    required String targetLang,
  }) async {
    final lower = endpoint.toLowerCase();
    final headers = <String, String>{
      'Content-Type': 'application/json',
      if (apiKey.isNotEmpty)
        'Authorization': lower.contains('deepl')
            ? 'DeepL-Auth-Key $apiKey'
            : 'Bearer $apiKey',
    };
    if (lower.contains('deepl')) {
      final response = await _dio.post<dynamic>(
        endpoint,
        data: jsonEncode({
          'text': [text],
          'target_lang': targetLang.toUpperCase().split('-').first,
        }),
        options: Options(headers: headers),
      );
      final map = _asMap(response.data);
      final translations = map?['translations'];
      if (translations is List && translations.isNotEmpty) {
        final first = translations.first;
        if (first is Map && first['text'] != null) {
          final out = first['text'].toString().trim();
          if (out.isNotEmpty) return out;
        }
      }
      throw ApiException('DeepL 翻译失败（HTTP ${response.statusCode}）');
    }

    final response = await _dio.post<dynamic>(
      endpoint,
      data: jsonEncode(
        buildOpenAiPayload(text: text, targetLang: targetLang, model: model),
      ),
      options: Options(headers: headers),
    );
    final map = _asMap(response.data);
    final choices = map?['choices'];
    if (choices is List && choices.isNotEmpty) {
      final first = choices.first;
      if (first is Map) {
        final msg = first['message'];
        if (msg is Map && msg['content'] != null) {
          final out = msg['content'].toString().trim();
          if (out.isNotEmpty) return out;
        }
      }
    }
    throw ApiException('自定义翻译接口失败（HTTP ${response.statusCode}）');
  }

  static Map<String, dynamic>? _asMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      return {for (final e in raw.entries) e.key.toString(): e.value};
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return {for (final e in decoded.entries) e.key.toString(): e.value};
        }
      } on FormatException {
        return null;
      }
    }
    return null;
  }
}
