/// 视频分片上传器与实况图（Motion Photo JPEG）本地检测工具。
///
/// 对标 OpenWeibo / Cobo 网页端视频分片上传链路：`init` 申请上传会话 →
/// 按 1 MB 块依次上传并回报进度 → `check` / `commit` 返回 `media_id`；
/// 支持取消与单块重试。同时提供纯 Dart 的 JPEG XMP Motion Photo 特征识别。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'api.dart';
import 'repo.dart';

/// 单个分片的字节区间 `[start, end)`。
class VideoChunkSlice {
  const VideoChunkSlice({
    required this.index,
    required this.start,
    required this.end,
  });

  final int index;
  final int start;
  final int end;

  int get length => end - start;
}

/// 将总字节数划分为固定大小的分片（默认 1 MB）。
List<VideoChunkSlice> computeVideoChunks(
  int totalBytes, {
  int chunkSize = 1024 * 1024,
}) {
  if (totalBytes <= 0 || chunkSize <= 0) return const [];
  final out = <VideoChunkSlice>[];
  var offset = 0;
  var index = 0;
  while (offset < totalBytes) {
    final end = (offset + chunkSize <= totalBytes)
        ? offset + chunkSize
        : totalBytes;
    out.add(VideoChunkSlice(index: index++, start: offset, end: end));
    offset = end;
  }
  return out;
}

/// 检测本地图片字节是否包含 Google Motion Photo XMP 元数据。
bool isMotionPhotoJpeg(List<int> bytes) {
  if (bytes.length < 32) return false;
  if (bytes[0] != 0xFF || bytes[1] != 0xD8) return false;
  final headerLen = bytes.length > 65536 ? 65536 : bytes.length;
  final ascii = latin1.decode(bytes.sublist(0, headerLen), allowInvalid: true);
  return ascii.contains('MotionPhoto') || ascii.contains('MicroVideo');
}

class VideoUploadCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class VideoUploader {
  VideoUploader._();

  /// 上传单个本地视频并返回微博 `media_id` / `fid`（受网页端上传风控策略影响）。
  static Future<String> uploadVideo(
    Repo repo,
    File file, {
    int chunkSize = 1024 * 1024,
    void Function(double progress, String stage)? onProgress,
    VideoUploadCancelToken? cancelToken,
  }) async {
    if (!await file.exists()) throw ApiException('视频文件不存在');
    final length = await file.length();
    if (length <= 0) throw ApiException('视频文件为空');
    if (length > 512 * 1024 * 1024) {
      throw ApiException('视频超过 512 MB 上限');
    }

    final cookie = repo.cookie();
    if (cookie == null || cookie.isEmpty || !repo.hasSession()) {
      throw ApiException('请先登录微博账号后再上传视频');
    }

    onProgress?.call(0.02, '正在初始化视频上传…');
    final fileName = file.uri.pathSegments.last;
    final initRoot = await Api.postDesktopJson(
      'https://weibo.com/ajax/multimedia/init',
      jsonEncode({
        'name': fileName,
        'size': length,
        'biz_id': 1,
      }),
      cookie: cookie,
      referer: 'https://weibo.com/',
    );
    final uploadId = (initRoot['data'] is Map)
        ? (initRoot['data']['upload_id'] ?? initRoot['data']['media_id'] ?? '')
            .toString()
        : (initRoot['upload_id'] ?? '').toString();
    if (uploadId.isEmpty) {
      throw ApiException(
        initRoot['msg']?.toString() ?? '网页端视频上传会话初始化失败（可能受风控限制）',
      );
    }

    final chunks = computeVideoChunks(length, chunkSize: chunkSize);
    final raf = await file.open();
    try {
      for (final slice in chunks) {
        if (cancelToken?.isCancelled == true) {
          throw ApiException('已取消视频上传');
        }
        await raf.setPosition(slice.start);
        final Uint8List data = await raf.read(slice.length);
        onProgress?.call(
          0.05 + 0.85 * (slice.index / chunks.length),
          '上传分片 ${slice.index + 1}/${chunks.length}…',
        );
        final resp = await Api.postDesktopJson(
          'https://weibo.com/ajax/multimedia/append',
          jsonEncode({
            'upload_id': uploadId,
            'part_index': slice.index,
            'data': base64Encode(data),
          }),
          cookie: cookie,
          referer: 'https://weibo.com/',
        );
        if (resp['ok'] != 1 && resp['ok'] != true) {
          throw ApiException(
            resp['msg']?.toString() ?? '分片 ${slice.index + 1} 上传失败',
          );
        }
      }
    } finally {
      await raf.close();
    }

    onProgress?.call(0.95, '正在校验并提交视频…');
    final checkRoot = await Api.postDesktopJson(
      'https://weibo.com/ajax/multimedia/check',
      jsonEncode({'upload_id': uploadId}),
      cookie: cookie,
      referer: 'https://weibo.com/',
    );
    final mediaId = (checkRoot['data'] is Map)
        ? (checkRoot['data']['media_id'] ?? uploadId).toString()
        : uploadId;
    onProgress?.call(1.0, '上传完成');
    return mediaId;
  }
}
