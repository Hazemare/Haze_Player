/// 路径里"文件夹"那一层的推导。
///
/// 单独放这里，是因为同一套推导原本存在两份：仓库层按文件夹分组时算一次，
/// MediaStore 记录（`DeviceMediaFile`）里又存了一份 getter。两边必须给出
/// **完全相同**的结果——分组用的 key 与显示名一旦不一致，同一个文件夹就会
/// 在列表里出现两次，或者整组归到「其他」。
abstract final class HazePath {
  /// 所在文件夹的绝对路径；路径没有父目录时返回空串。
  static String folderOf(String path) {
    if (path.isEmpty) return '';
    final int slash = path.lastIndexOf('/');
    if (slash <= 0) return '';
    return path.substring(0, slash);
  }

  /// 文件夹的显示名；空路径（拿不到 `_data` 的条目）统一归到「其他」。
  static String folderNameOf(String folderPath) {
    if (folderPath.isEmpty) return '其他';
    final int slash = folderPath.lastIndexOf('/');
    return slash < 0 ? folderPath : folderPath.substring(slash + 1);
  }
}
