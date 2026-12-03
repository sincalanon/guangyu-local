import 'dart:convert';
import 'dart:typed_data';

/// Binary WebSocket frames shared with `local_server/xiaoyu_server/protocol.py`:
/// 1 byte kind | 4 bytes big-endian header length | JSON header | payload.
abstract final class LocalFrameKind {
  static const micPcm = 1;
  static const audioClip = 2;
  static const videoFrame = 3;
}

class LocalFrame {
  const LocalFrame(this.kind, this.header, this.payload);
  final int kind;
  final Map<String, dynamic> header;
  final Uint8List payload;
}

Uint8List packLocalFrame(
  int kind,
  Uint8List payload, [
  Map<String, dynamic>? header,
]) {
  final head = header == null || header.isEmpty
      ? Uint8List(0)
      : utf8.encode(jsonEncode(header));
  final out = Uint8List(5 + head.length + payload.length);
  final view = ByteData.sublistView(out);
  view.setUint8(0, kind);
  view.setUint32(1, head.length, Endian.big);
  out.setRange(5, 5 + head.length, head);
  out.setRange(5 + head.length, out.length, payload);
  return out;
}

LocalFrame unpackLocalFrame(Uint8List data) {
  if (data.length < 5) throw const FormatException('frame too short');
  final view = ByteData.sublistView(data);
  final kind = view.getUint8(0);
  final length = view.getUint32(1, Endian.big);
  if (5 + length > data.length) {
    throw const FormatException('header out of range');
  }
  final header = length == 0
      ? <String, dynamic>{}
      : Map<String, dynamic>.from(
          jsonDecode(utf8.decode(data.sublist(5, 5 + length))) as Map,
        );
  return LocalFrame(kind, header, Uint8List.sublistView(data, 5 + length));
}
