import 'dart:convert';
import 'dart:typed_data';

/// What the radio's firmware says about a delivery receipt (ACK).
///
/// Only [proven] means the node the message was addressed to received it.
/// The firmware sets this; the app never works it out for itself.
enum BastionAckProof {
  /// The receipt carried a proof that checked out against the recipient's key.
  proven,

  /// The receipt carried a proof that did not check out: someone answered
  /// for the recipient without its key. Treated as not delivered.
  forged,

  /// A proof came, but the radio had no key to check it against.
  noKey,

  /// No proof: older firmware, a build without PKI, or a relay settled it
  /// first. Delivered, but not proven to be by the recipient.
  unproven,
}

/// Minimal Meshtastic MeshPacket/Data codec for UTF-8 text messaging.
///
/// Field numbers mirror the official Meshtastic protobuf schema. Keeping this
/// small avoids coupling the transport layer to generated protobuf sources.
abstract final class MeshtasticTextCodec {
  static const int textMessagePort = 1;
  static const int broadcastNode = 0xffffffff;

  /// Data.bitfield bit 2 (protobufs v2.8.3): sent by a bot or script, not
  /// typed by a person. Self-reported, so advisory only. Firmware that
  /// predates it relays the bit untouched and otherwise ignores it.
  static const int isAutomationBit = 1 << 2;

  static MeshtasticTextMessage? decodeMeshPacket(Uint8List bytes) {
    var offset = 0;
    var from = 0;
    var to = 0;
    var channel = 0;
    var packetId = 0;
    int? rxTime;
    double? rxSnr;
    var viaMqtt = false;
    var hopLimit = 0, hopStart = 0, relayNode = 0;
    int? rxRssi;
    var pkiEncrypted = false, signed = false;
    Uint8List? decoded;

    while (offset < bytes.length) {
      final key = _readVarint(bytes, offset);
      offset = key.next;
      final field = key.value >> 3;
      final wire = key.value & 7;
      if (field == 1 && wire == 5) {
        from = _readFixed32(bytes, offset);
        offset += 4;
      } else if (field == 2 && wire == 5) {
        to = _readFixed32(bytes, offset);
        offset += 4;
      } else if (field == 3 && wire == 0) {
        final v = _readVarint(bytes, offset);
        channel = v.value;
        offset = v.next;
      } else if (field == 4 && wire == 2) {
        final v = _readBytes(bytes, offset);
        decoded = v.bytes;
        offset = v.next;
      } else if (field == 6 && wire == 5) {
        packetId = _readFixed32(bytes, offset);
        offset += 4;
      } else if (field == 7 && wire == 5) {
        rxTime = _readFixed32(bytes, offset);
        offset += 4;
      } else if (field == 8 && wire == 5) {
        _require(bytes, offset, 4);
        rxSnr = ByteData.sublistView(bytes, offset, offset + 4)
            .getFloat32(0, Endian.little);
        offset += 4;
      } else if (field == 14 && wire == 0) {
        final v = _readVarint(bytes, offset);
        viaMqtt = v.value != 0;
        offset = v.next;
      } else if ((field == 17 || field == 22) && wire == 0) {
        final v = _readVarint(bytes, offset);
        offset = v.next;
        if (field == 17) pkiEncrypted = v.value != 0;
        if (field == 22) signed = v.value != 0;
      } else if ((field == 9 || field == 12 || field == 15 || field == 19) && wire == 0) {
        final v = _readVarint(bytes, offset);
        offset = v.next;
        switch (field) {
          case 9:
            hopLimit = v.value;
          case 12:
            final rssi = v.value.toSigned(32);
            rxRssi = rssi == 0 ? null : rssi;
          case 15:
            hopStart = v.value;
          case 19:
            relayNode = v.value;
        }
      } else {
        offset = _skip(bytes, offset, wire);
      }
    }

    if (decoded == null) return null;
    final data = _decodeData(decoded);
    if (data == null || data.port != textMessagePort) return null;
    return MeshtasticTextMessage(
      packetId: packetId,
      from: from,
      to: to,
      channel: channel,
      text: utf8.decode(data.payload, allowMalformed: true),
      rxTime: rxTime,
      rxSnr: rxSnr,
      replyId: data.replyId == 0 ? null : data.replyId,
      isReaction: data.emoji != 0,
      viaMqtt: viaMqtt,
      // Firmware before 2.3 leaves hop_start at 0, so hops can't be known.
      hops: hopStart > 0 && hopStart >= hopLimit ? hopStart - hopLimit : null,
      hopsLeft: hopStart > 0 ? hopLimit : null,
      rxRssi: rxRssi,
      relayNode: relayNode == 0 ? null : relayNode & 0xff,
      pkiEncrypted: pkiEncrypted,
      signed: signed,
      isAutomation: data.bitfield & isAutomationBit != 0,
    );
  }

  /// Parse a routing response correlated with an outgoing direct-message ID.
  /// Routing error 0 means an ACK; nonzero values are delivery failures.
  static ({int requestId, int from, int errorReason, BastionAckProof proof})?
      decodeRoutingAck(Uint8List bytes) {
    var offset = 0;
    var from = 0;
    var proofStatus = 0;
    Uint8List? decoded;
    while (offset < bytes.length) {
      final tag = _readVarint(bytes, offset);
      offset = tag.next;
      final field = tag.value >> 3;
      final wire = tag.value & 7;
      if (field == 1 && wire == 5) {
        from = _readFixed32(bytes, offset);
        offset += 4;
      } else if (field == 4 && wire == 2) {
        final value = _readBytes(bytes, offset);
        decoded = value.bytes;
        offset = value.next;
      } else if (field == 23 && wire == 0) {
        // MeshPacket.ack_proof_status, set by the firmware (2.8+).
        final value = _readVarint(bytes, offset);
        proofStatus = value.value;
        offset = value.next;
      } else {
        offset = _skip(bytes, offset, wire);
      }
    }
    if (decoded == null) return null;
    offset = 0;
    var port = 0;
    var requestId = 0;
    Uint8List? routing;
    while (offset < decoded.length) {
      final tag = _readVarint(decoded, offset);
      offset = tag.next;
      final field = tag.value >> 3;
      final wire = tag.value & 7;
      if (field == 1 && wire == 0) {
        final value = _readVarint(decoded, offset);
        port = value.value;
        offset = value.next;
      } else if (field == 2 && wire == 2) {
        final value = _readBytes(decoded, offset);
        routing = value.bytes;
        offset = value.next;
      } else if (field == 6 && wire == 5) {
        requestId = _readFixed32(decoded, offset);
        offset += 4;
      } else {
        offset = _skip(decoded, offset, wire);
      }
    }
    if (port != 5 || requestId == 0 || routing == null) return null;
    offset = 0;
    int? errorReason;
    while (offset < routing.length) {
      final tag = _readVarint(routing, offset);
      offset = tag.next;
      if ((tag.value >> 3) == 3 && (tag.value & 7) == 0) {
        final value = _readVarint(routing, offset);
        errorReason = value.value;
        offset = value.next;
      } else {
        offset = _skip(routing, offset, tag.value & 7);
      }
    }
    if (errorReason == null) return null;
    final proof = switch (proofStatus) {
      1 => BastionAckProof.proven,
      2 => BastionAckProof.forged,
      3 => BastionAckProof.noKey,
      // 0 (absent) and any value newer firmware adds: not proven.
      _ => BastionAckProof.unproven,
    };
    return (requestId: requestId, from: from, errorReason: errorReason, proof: proof);
  }

  static Uint8List toRadioText({
    required String text,
    required int destination,
    int channel = 0,
    required int packetId,
    bool wantAck = false,
    int? replyId,
    bool reaction = false,
    bool automation = false,
  }) {
    if (packetId <= 0 || packetId > 0xffffffff) {
      throw ArgumentError.value(packetId, 'packetId', 'must be a non-zero uint32');
    }
    if (destination < 0 || destination > 0xffffffff) {
      throw ArgumentError.value(destination, 'destination', 'must be a uint32');
    }
    final payload = utf8.encode(text);
    if (payload.isEmpty) throw ArgumentError.value(text, 'text', 'must not be empty');

    // A reaction is an emoji text with Data.reply_id (7) and Data.emoji (8).
    final data = <int>[
      0x08, textMessagePort,
      0x12, ..._varint(payload.length), ...payload,
      if (replyId != null) 0x3d, if (replyId != null) ..._fixed32(replyId),
      if (reaction) 0x45, if (reaction) ..._fixed32(1),
      // Data.bitfield (9). The firmware ORs in ok_to_mqtt itself.
      if (automation) 0x48, if (automation) isAutomationBit,
    ];
    final packet = <int>[
      0x15, ..._fixed32(destination),
      if (channel != 0) 0x18, if (channel != 0) ..._varint(channel),
      0x22, ..._varint(data.length), ...data,
      0x35, ..._fixed32(packetId),
      if (wantAck) 0x50, if (wantAck) 0x01,
    ];
    return Uint8List.fromList([
      0x0a, ..._varint(packet.length), ...packet,
    ]);
  }

  static _DataPayload? _decodeData(Uint8List bytes) {
    var offset = 0;
    var port = 0;
    var replyId = 0;
    var emoji = 0;
    var bitfield = 0;
    Uint8List? payload;
    while (offset < bytes.length) {
      final key = _readVarint(bytes, offset);
      offset = key.next;
      final field = key.value >> 3;
      final wire = key.value & 7;
      if (field == 1 && wire == 0) {
        final v = _readVarint(bytes, offset);
        port = v.value;
        offset = v.next;
      } else if (field == 2 && wire == 2) {
        final v = _readBytes(bytes, offset);
        payload = v.bytes;
        offset = v.next;
      } else if (field == 7 && wire == 5) {
        replyId = _readFixed32(bytes, offset);
        offset += 4;
      } else if (field == 8 && wire == 5) {
        emoji = _readFixed32(bytes, offset);
        offset += 4;
      } else if (field == 9 && wire == 0) {
        final v = _readVarint(bytes, offset);
        bitfield = v.value;
        offset = v.next;
      } else {
        offset = _skip(bytes, offset, wire);
      }
    }
    return payload == null
        ? null
        : _DataPayload(port, payload, replyId, emoji, bitfield);
  }

  static List<int> _varint(int value) {
    final out = <int>[];
    var v = value;
    do {
      var b = v & 0x7f;
      v >>= 7;
      if (v != 0) b |= 0x80;
      out.add(b);
    } while (v != 0);
    return out;
  }

  static List<int> _fixed32(int value) => [
        value & 0xff,
        (value >> 8) & 0xff,
        (value >> 16) & 0xff,
        (value >> 24) & 0xff,
      ];

  static int _readFixed32(Uint8List bytes, int offset) {
    _require(bytes, offset, 4);
    return ByteData.sublistView(bytes, offset, offset + 4)
        .getUint32(0, Endian.little);
  }

  static _Varint _readVarint(Uint8List bytes, int start) {
    var value = 0, shift = 0, offset = start;
    while (offset < bytes.length && shift < 64) {
      final b = bytes[offset++];
      value |= (b & 0x7f) << shift;
      if ((b & 0x80) == 0) return _Varint(value, offset);
      shift += 7;
    }
    throw const FormatException('Invalid protobuf varint.');
  }

  static _Bytes _readBytes(Uint8List bytes, int offset) {
    final len = _readVarint(bytes, offset);
    final end = len.next + len.value;
    if (end > bytes.length) throw const FormatException('Truncated protobuf bytes.');
    return _Bytes(Uint8List.sublistView(bytes, len.next, end), end);
  }

  static int _skip(Uint8List bytes, int offset, int wire) {
    switch (wire) {
      case 0:
        return _readVarint(bytes, offset).next;
      case 1:
        _require(bytes, offset, 8);
        return offset + 8;
      case 2:
        return _readBytes(bytes, offset).next;
      case 5:
        _require(bytes, offset, 4);
        return offset + 4;
      default:
        throw FormatException('Unsupported protobuf wire type $wire.');
    }
  }

  static void _require(Uint8List bytes, int offset, int length) {
    if (offset + length > bytes.length) {
      throw const FormatException('Truncated protobuf field.');
    }
  }
}

class MeshtasticTextMessage {
  const MeshtasticTextMessage({
    required this.packetId,
    required this.from,
    required this.to,
    required this.channel,
    required this.text,
    this.rxTime,
    this.rxSnr,
    this.replyId,
    this.isReaction = false,
    this.viaMqtt = false,
    this.hops,
    this.hopsLeft,
    this.rxRssi,
    this.relayNode,
    this.pkiEncrypted = false,
    this.signed = false,
    this.replayed = false,
    this.isAutomation = false,
  });

  final int packetId;
  final int from;
  final int to;
  final int channel;
  final String text;
  final int? rxTime;
  final double? rxSnr;

  /// The packet this message answers or reacts to.
  final int? replyId;

  /// Whether [text] is an emoji reaction to [replyId].
  final bool isReaction;

  /// Whether the packet reached the radio over MQTT rather than LoRa.
  final bool viaMqtt;

  /// Relays the packet passed through: 0 means heard directly. Null when
  /// the sender's firmware doesn't report it.
  final int? hops;

  /// Relays the packet may still pass through (its hop limit). 0 means no
  /// radio will forward it again. Null when the sender's firmware doesn't
  /// report it.
  final int? hopsLeft;

  /// Received signal strength in dBm, when the radio reports it.
  final int? rxRssi;

  /// Last byte of the node number of the radio that relayed it last.
  final int? relayNode;

  /// The firmware decrypted it with this node's private key (a PKI direct
  /// message), so only this node could read it.
  final bool pkiEncrypted;

  /// The firmware checked the sender's signature and it was valid. False
  /// also when the sender didn't sign or the firmware doesn't report it.
  final bool signed;
  /// Replayed from a store-and-forward router's history: old, not new.
  final bool replayed;

  /// The sender flagged it as sent by a bot or script (Data.bitfield
  /// is_automation). Self-reported: a hint, not proof.
  final bool isAutomation;

  bool get isBroadcast => to == MeshtasticTextCodec.broadcastNode;
}

class _DataPayload {
  const _DataPayload(
      this.port, this.payload, this.replyId, this.emoji, this.bitfield);
  final int port;
  final Uint8List payload;
  final int replyId;
  final int emoji;
  final int bitfield;
}

class _Varint {
  const _Varint(this.value, this.next);
  final int value;
  final int next;
}

class _Bytes {
  const _Bytes(this.bytes, this.next);
  final Uint8List bytes;
  final int next;
}
