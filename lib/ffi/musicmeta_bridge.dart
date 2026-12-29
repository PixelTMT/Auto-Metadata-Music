import 'dart:ffi' as ffi;
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/services.dart';
import 'package:ffi/ffi.dart' as pkg_ffi;

// FFI signatures
typedef ScanDirC = ffi.Pointer<pkg_ffi.Utf8> Function(ffi.Pointer<pkg_ffi.Utf8>, ffi.Bool);
typedef ScanDirDart = ffi.Pointer<pkg_ffi.Utf8> Function(ffi.Pointer<pkg_ffi.Utf8>, bool);

typedef ReadFileC = ffi.Pointer<pkg_ffi.Utf8> Function(ffi.Pointer<pkg_ffi.Utf8>, ffi.Pointer<pkg_ffi.Utf8>);
typedef ReadFileDart = ffi.Pointer<pkg_ffi.Utf8> Function(ffi.Pointer<pkg_ffi.Utf8>, ffi.Pointer<pkg_ffi.Utf8>);

typedef ProcessFileC = ffi.Pointer<pkg_ffi.Utf8> Function(
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
);
typedef ProcessFileDart = ffi.Pointer<pkg_ffi.Utf8> Function(
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
);

typedef ApplyProposalC = ffi.Pointer<pkg_ffi.Utf8> Function(
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Bool,
    ffi.Pointer<pkg_ffi.Utf8>,
);
typedef ApplyProposalDart = ffi.Pointer<pkg_ffi.Utf8> Function(
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    ffi.Pointer<pkg_ffi.Utf8>,
    bool,
    ffi.Pointer<pkg_ffi.Utf8>,
);

typedef CheckRepairC = ffi.Bool Function(ffi.Pointer<pkg_ffi.Utf8>);
typedef CheckRepairDart = bool Function(ffi.Pointer<pkg_ffi.Utf8>);

typedef RepairFileC = ffi.Bool Function(ffi.Pointer<pkg_ffi.Utf8>);
typedef RepairFileDart = bool Function(ffi.Pointer<pkg_ffi.Utf8>);

typedef GetCoverC = ffi.Pointer<pkg_ffi.Utf8> Function(ffi.Pointer<pkg_ffi.Utf8>);
typedef GetCoverDart = ffi.Pointer<pkg_ffi.Utf8> Function(ffi.Pointer<pkg_ffi.Utf8>);

typedef FreeStringC = ffi.Void Function(ffi.Pointer<pkg_ffi.Utf8>);
typedef FreeStringDart = void Function(ffi.Pointer<pkg_ffi.Utf8>);

class MusicMetaBridge {
  bool _loaded = false;
  late final ffi.DynamicLibrary _dylib;
  late final ScanDirDart _scanDir;
  late final ReadFileDart _readFile;
  late final ProcessFileDart _processFile;
  late final ApplyProposalDart _applyProposal;
  late final CheckRepairDart _checkRepair;
  late final RepairFileDart _repairFile;
  late final GetCoverDart _getCover;
  late final FreeStringDart _freeString;

  MusicMetaBridge();

  void _ensureLoaded() {
    if (_loaded) return;
    if (Platform.isAndroid) {
      _dylib = ffi.DynamicLibrary.open("libmusicmeta_core.so");
    } else if (Platform.isWindows) {
      _dylib = ffi.DynamicLibrary.open("musicmeta_core.dll");
    } else if (Platform.isLinux) {
      _dylib = ffi.DynamicLibrary.open("libmusicmeta_core.so");
    } else if (Platform.isMacOS) {
      _dylib = ffi.DynamicLibrary.open("libmusicmeta_core.dylib");
    } else {
      throw UnsupportedError("Platform not supported");
    }

    _scanDir = _dylib.lookupFunction<ScanDirC, ScanDirDart>("musicmeta_scan_dir");
    _readFile = _dylib.lookupFunction<ReadFileC, ReadFileDart>("musicmeta_read_file");
    _processFile = _dylib.lookupFunction<ProcessFileC, ProcessFileDart>("musicmeta_process_file");
    _applyProposal = _dylib.lookupFunction<ApplyProposalC, ApplyProposalDart>("musicmeta_apply_proposal");
    _checkRepair = _dylib.lookupFunction<CheckRepairC, CheckRepairDart>("musicmeta_check_repair");
    _repairFile = _dylib.lookupFunction<RepairFileC, RepairFileDart>("musicmeta_repair_file");
    _getCover = _dylib.lookupFunction<GetCoverC, GetCoverDart>("musicmeta_get_cover");
    _freeString = _dylib.lookupFunction<FreeStringC, FreeStringDart>("musicmeta_free_string");
    _loaded = true;
  }

  String _ptrToString(ffi.Pointer<pkg_ffi.Utf8> ptr) {
    if (ptr == ffi.nullptr) return "";
    final str = ptr.toDartString();
    _freeString(ptr);
    return str;
  }

  Map<String, dynamic> scanDir(String dir, bool skipTagged) {
    _ensureLoaded();
    final cDir = dir.toNativeUtf8();
    final ptr = _scanDir(cDir, skipTagged);
    pkg_ffi.malloc.free(cDir);
    final jsonStr = _ptrToString(ptr);
    try {
      return jsonDecode(jsonStr);
    } catch (e) {
      return {"error": e.toString(), "files": []};
    }
  }

  Map<String, dynamic> readFile(String path, String root) {
    _ensureLoaded();
    final cPath = path.toNativeUtf8();
    final cRoot = root.toNativeUtf8();
    final ptr = _readFile(cPath, cRoot);
    pkg_ffi.malloc.free(cPath);
    pkg_ffi.malloc.free(cRoot);
    final jsonStr = _ptrToString(ptr);
    try {
      return jsonDecode(jsonStr);
    } catch (e) {
      return {"error": e.toString()};
    }
  }

  Map<String, dynamic> processFile(
    String path,
    String root,
    String cachePath,
    String appKey,
    String? userKey,
    String? userAgent,
  ) {
    _ensureLoaded();
    final cPath = path.toNativeUtf8();
    final cRoot = root.toNativeUtf8();
    final cCache = cachePath.toNativeUtf8();
    final cAppKey = appKey.toNativeUtf8();
    final cUserKey = userKey != null ? userKey.toNativeUtf8() : ffi.nullptr.cast<pkg_ffi.Utf8>();
    final cUa = userAgent != null ? userAgent.toNativeUtf8() : ffi.nullptr.cast<pkg_ffi.Utf8>();

    final ptr = _processFile(cPath, cRoot, cCache, cAppKey, cUserKey, cUa);

    pkg_ffi.malloc.free(cPath);
    pkg_ffi.malloc.free(cRoot);
    pkg_ffi.malloc.free(cCache);
    pkg_ffi.malloc.free(cAppKey);
    if (userKey != null) pkg_ffi.malloc.free(cUserKey);
    if (userAgent != null) pkg_ffi.malloc.free(cUa);

    final jsonStr = _ptrToString(ptr);
    try {
      return jsonDecode(jsonStr);
    } catch (e) {
      return {"error": e.toString()};
    }
  }

  Map<String, dynamic> applyProposal(
    String path,
    Map<String, dynamic> proposedFields,
    String? releaseId,
    bool noCover,
    String? userAgent,
  ) {
    _ensureLoaded();
    final cPath = path.toNativeUtf8();
    final cProp = jsonEncode(proposedFields).toNativeUtf8();
    final cRel = releaseId != null ? releaseId.toNativeUtf8() : ffi.nullptr.cast<pkg_ffi.Utf8>();
    final cUa = userAgent != null ? userAgent.toNativeUtf8() : ffi.nullptr.cast<pkg_ffi.Utf8>();

    final ptr = _applyProposal(cPath, cProp, cRel, noCover, cUa);

    pkg_ffi.malloc.free(cPath);
    pkg_ffi.malloc.free(cProp);
    if (releaseId != null) pkg_ffi.malloc.free(cRel);
    if (userAgent != null) pkg_ffi.malloc.free(cUa);

    final jsonStr = _ptrToString(ptr);
    try {
      return jsonDecode(jsonStr);
    } catch (e) {
      return {"success": false, "error": e.toString()};
    }
  }

  bool checkRepair(String path) {
    _ensureLoaded();
    final cPath = path.toNativeUtf8();
    final res = _checkRepair(cPath);
    pkg_ffi.malloc.free(cPath);
    return res;
  }

  bool repairFile(String path) {
    _ensureLoaded();
    final cPath = path.toNativeUtf8();
    final res = _repairFile(cPath);
    pkg_ffi.malloc.free(cPath);
    return res;
  }

  /// Returns embedded cover as base64 in `data` (null when absent) plus `mime`.
  Map<String, dynamic> getCover(String path) {
    _ensureLoaded();
    final cPath = path.toNativeUtf8();
    final ptr = _getCover(cPath);
    pkg_ffi.malloc.free(cPath);
    final jsonStr = _ptrToString(ptr);
    try {
      return jsonDecode(jsonStr);
    } catch (e) {
      return {"data": null};
    }
  }

  // FFI calls are synchronous; run them on a worker isolate so the UI never blocks.
  // Each closure builds its own bridge because native handles cannot cross isolates.
  Future<Map<String, dynamic>> scanDirAsync(String dir, bool skipTagged) {
    return Isolate.run(() => MusicMetaBridge().scanDir(dir, skipTagged));
  }

  Future<Map<String, dynamic>> readFileAsync(String path, String root) {
    return Isolate.run(() => MusicMetaBridge().readFile(path, root));
  }

  Future<Map<String, dynamic>> processFileAsync(
    String path,
    String root,
    String cachePath,
    String appKey,
    String? userKey,
    String? userAgent,
  ) {
    return Isolate.run(() => MusicMetaBridge().processFile(path, root, cachePath, appKey, userKey, userAgent));
  }

  Future<Map<String, dynamic>> applyProposalAsync(
    String path,
    Map<String, dynamic> proposedFields,
    String? releaseId,
    bool noCover,
    String? userAgent,
  ) {
    return Isolate.run(() => MusicMetaBridge().applyProposal(path, proposedFields, releaseId, noCover, userAgent));
  }

  Future<bool> checkRepairAsync(String path) {
    return Isolate.run(() => MusicMetaBridge().checkRepair(path));
  }

  Future<bool> repairFileAsync(String path) {
    return Isolate.run(() => MusicMetaBridge().repairFile(path));
  }

  Future<Map<String, dynamic>> getCoverAsync(String path) {
    return Isolate.run(() => MusicMetaBridge().getCover(path));
  }

  static final Map<String, Future<Map<String, dynamic>>> _inFlight = {};

  /// Reuses the running work when the same file is opened again before it finishes.
  static Future<Map<String, dynamic>> processFileShared({
    required String path,
    required String root,
    required String cachePath,
    required String appKey,
    String? userKey,
    String? userAgent,
  }) {
    final key = "$cachePath|$path";
    final running = _inFlight[key];
    if (running != null) return running;
    final future = MusicMetaBridge().processFileAsync(path, root, cachePath, appKey, userKey, userAgent);
    _inFlight[key] = future;
    future.whenComplete(() => _inFlight.remove(key)).ignore();
    return future;
  }

  static const _mediaScanChannel = MethodChannel('com.musicmeta.app/mediascan');
  static const _storageChannel = MethodChannel('com.musicmeta.app/storage');

  static Future<void> notifyMediaScanner(String path) async {
    if (!Platform.isAndroid) return;
    try {
      await _mediaScanChannel.invokeMethod('scanFile', {'path': path});
    } catch (_) {}
  }

  static Future<bool> hasStoragePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _storageChannel.invokeMethod<bool>('hasStoragePermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestStoragePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _storageChannel.invokeMethod<bool>('requestStoragePermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> resolveAndroidDirectoryUri(Uri uri) async {
    if (!Platform.isAndroid) return uri.toFilePath();
    try {
      return await _storageChannel.invokeMethod<String>('resolveTreeUri', {'uri': uri.toString()});
    } catch (_) {
      return null;
    }
  }
}
