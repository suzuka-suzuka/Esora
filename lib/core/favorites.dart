import 'package:flutter/foundation.dart';

/// 收藏图片。图库那边做（复制一份到收藏文件夹），生成页的图片工具条用它放收藏按钮。
abstract interface class ImageFavorites implements Listenable {
  bool isFavoriteFile(String path);

  /// 收藏或取消收藏这个文件。没做成（文件被占用、盘满了）返回 false。
  Future<bool> toggleFavoriteFile(String path);
}
