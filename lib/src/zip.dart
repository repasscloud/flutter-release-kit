import 'dart:io';
import 'dart:typed_data';

import 'shell.dart';

/// Reads one entry from a zip file (an .aab or .apk) without external tools.
///
/// Supports stored and deflated entries, which is all Android tooling writes.
/// Returns null when [name] is not in the archive.
List<int>? readZipEntry(String zipPath, String name) {
  final bytes = File(zipPath).readAsBytesSync();
  final data = ByteData.sublistView(bytes);

  // End of central directory: signature 0x06054b50, within the last 64 KiB + 22 bytes.
  var eocd = -1;
  final searchStart = bytes.length - 22;
  final searchEnd = (bytes.length - 22 - 0xFFFF).clamp(0, bytes.length);
  for (var i = searchStart; i >= searchEnd; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw FrkException('$zipPath is not a zip archive');

  final entries = data.getUint16(eocd + 10, Endian.little);
  var offset = data.getUint32(eocd + 16, Endian.little);
  final wanted = name.codeUnits;

  for (var n = 0; n < entries; n++) {
    if (data.getUint32(offset, Endian.little) != 0x02014b50) {
      throw FrkException('$zipPath has a damaged central directory');
    }
    final method = data.getUint16(offset + 10, Endian.little);
    final compressedSize = data.getUint32(offset + 20, Endian.little);
    final nameLength = data.getUint16(offset + 28, Endian.little);
    final extraLength = data.getUint16(offset + 30, Endian.little);
    final commentLength = data.getUint16(offset + 32, Endian.little);
    final localHeader = data.getUint32(offset + 42, Endian.little);
    final entryName = bytes.sublist(offset + 46, offset + 46 + nameLength);

    if (_sameBytes(entryName, wanted)) {
      if (compressedSize == 0xFFFFFFFF || localHeader == 0xFFFFFFFF) {
        throw FrkException('$zipPath uses zip64 for $name, which frk cannot read');
      }
      final localNameLength = data.getUint16(localHeader + 26, Endian.little);
      final localExtraLength = data.getUint16(localHeader + 28, Endian.little);
      final start = localHeader + 30 + localNameLength + localExtraLength;
      final raw = bytes.sublist(start, start + compressedSize);
      switch (method) {
        case 0:
          return raw;
        case 8:
          return ZLibCodec(raw: true).decode(raw);
        default:
          throw FrkException('$zipPath stores $name with unsupported compression ($method)');
      }
    }
    offset += 46 + nameLength + extraLength + commentLength;
  }
  return null;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
