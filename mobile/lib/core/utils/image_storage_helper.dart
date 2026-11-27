import 'dart:io';
import 'package:path_provider/path_provider.dart';

import 'id_generator.dart';

/// Directory name inside application documents for persisted bike photos.
const String _kBikePhotosDirName = 'bike_photos';

/// Directory name inside application documents for persisted profile avatars.
const String _kProfileAvatarsDirName = 'profile_avatars';

/// Extracts a safe lowercase file extension from [path], defaulting to `'jpg'`.
String _safeExtension(String path) {
  final fileName = path.split(RegExp(r'[/\\]')).last;
  final dot = fileName.lastIndexOf('.');
  if (dot == -1 || dot == fileName.length - 1) return 'jpg';
  final ext = fileName.substring(dot + 1).toLowerCase();
  return RegExp(r'^[a-z0-9]{1,8}$').hasMatch(ext) ? ext : 'jpg';
}

/// Normalizes a filesystem path for prefix comparisons across platforms.
String _normalizePath(String path) => path.replaceAll('\\', '/');

/// Helper for copying camera/gallery photos into persistent application documents storage.
Future<String> persistBikePhoto(String originalPath) async {
  try {
    if (originalPath.isEmpty || originalPath.startsWith('assets/')) {
      return originalPath;
    }
    final file = File(originalPath);
    if (!await file.exists()) return originalPath;

    final appDir = await getApplicationDocumentsDirectory();
    final photosDir = Directory('${appDir.path}/$_kBikePhotosDirName');
    if (!await photosDir.exists()) {
      await photosDir.create(recursive: true);
    }

    // If already in bike_photos, return as is.
    if (_normalizePath(originalPath).startsWith(_normalizePath(photosDir.path))) {
      return originalPath;
    }

    final ext = _safeExtension(originalPath);
    final newPath = '${photosDir.path}/${generateId('bike')}.$ext';
    final saved = await file.copy(newPath);
    return saved.path;
  } catch (_) {
    return originalPath;
  }
}

/// Copies a picked profile avatar into persistent `<appDocs>/profile_avatars/`
/// storage so OS cache purges or "Clear cache" never wipe the rider's photo.
///
/// Returns `null` if [originalPath] is empty or the file does not exist.
Future<String?> persistProfileAvatar(
  String originalPath, {
  Future<Directory> Function()? getDocsDir,
}) async {
  try {
    final trimmed = originalPath.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('assets/')) return trimmed;

    final sourceFile = File(trimmed);
    if (!await sourceFile.exists()) return null;

    final appDir = await (getDocsDir ?? getApplicationDocumentsDirectory)();
    final avatarsDir = Directory('${appDir.path}/$_kProfileAvatarsDirName');
    if (!await avatarsDir.exists()) {
      await avatarsDir.create(recursive: true);
    }

    if (_normalizePath(trimmed).startsWith(_normalizePath(avatarsDir.path))) {
      return trimmed;
    }

    final ext = _safeExtension(trimmed);
    final newPath = '${avatarsDir.path}/${generateId('avatar')}.$ext';
    final copied = await sourceFile.copy(newPath);
    return copied.path;
  } catch (_) {
    return null;
  }
}

/// Migrates a legacy [currentPath] profile avatar out of temporary cache (or
/// any non-permanent path) into `<appDocs>/profile_avatars/`.
///
/// - Returns `null` if [currentPath] is empty or the file no longer exists on
///   disk (so callers can safely clear a broken path without crashing).
/// - If the file already lives in `<appDocs>/profile_avatars/`, returns it
///   unchanged.
/// - If the file exists in temporary cache, moves it into permanent storage
///   and best-effort removes the old temp file.
Future<String?> migrateProfileAvatarIfNeeded(
  String? currentPath, {
  Future<Directory> Function()? getDocsDir,
  Future<Directory> Function()? getTempDir,
}) async {
  if (currentPath == null) return null;
  final trimmed = currentPath.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('assets/')) return trimmed;

  try {
    final file = File(trimmed);
    if (!await file.exists()) {
      // File was purged from cache or deleted — clear the dead reference.
      return null;
    }

    final appDir = await (getDocsDir ?? getApplicationDocumentsDirectory)();
    final avatarsDir = Directory('${appDir.path}/$_kProfileAvatarsDirName');
    if (_normalizePath(trimmed).startsWith(_normalizePath(avatarsDir.path))) {
      return trimmed;
    }

    final persisted = await persistProfileAvatar(
      trimmed,
      getDocsDir: () async => appDir,
    );
    if (persisted == null) return null;

    // If the source lived inside the temporary cache directory, remove the
    // old temp copy so the migration acts as a clean one-time move.
    try {
      final tempDir = await (getTempDir ?? getTemporaryDirectory)();
      if (_normalizePath(trimmed).startsWith(_normalizePath(tempDir.path)) &&
          _normalizePath(persisted) != _normalizePath(trimmed)) {
        await file.delete();
      }
    } catch (_) {
      // Ignore cleanup errors on temp files.
    }

    return persisted;
  } catch (_) {
    return null;
  }
}
