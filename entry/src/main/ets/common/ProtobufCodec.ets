// Zero-dependency Strict-ArkTS Protobuf Wire Format Encoder / Decoder
// Supports Wire Types: 0 (Varint / uint32 / uint64 / int32 / bool / enum),
// 1 (fixed64), 2 (bytes / string / embedded message), 5 (fixed32).

export class Utf8Codec {
  static encode(input: string): Uint8Array {
    const out: number[] = [];
    for (let i = 0; i < input.length; i++) {
      let codePoint = input.charCodeAt(i);
      if (codePoint >= 0xD800 && codePoint <= 0xDBFF && i + 1 < input.length) {
        const next = input.charCodeAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          codePoint = ((codePoint - 0xD800) << 10) + (next - 0xDC00) + 0x10000;
          i++;
        }
      }
      if (codePoint <= 0x7F) {
        out.push(codePoint);
      } else if (codePoint <= 0x7FF) {
        out.push(0xC0 | (codePoint >> 6));
        out.push(0x80 | (codePoint & 0x3F));
      } else if (codePoint <= 0xFFFF) {
        out.push(0xE0 | (codePoint >> 12));
        out.push(0x80 | ((codePoint >> 6) & 0x3F));
        out.push(0x80 | (codePoint & 0x3F));
      } else {
        out.push(0xF0 | (codePoint >> 18));
        out.push(0x80 | ((codePoint >> 12) & 0x3F));
        out.push(0x80 | ((codePoint >> 6) & 0x3F));
        out.push(0x80 | (codePoint & 0x3F));
      }
    }
    return new Uint8Array(out);
  }

  static decode(bytes: Uint8Array): string {
    let result = '';
    let i = 0;
    while (i < bytes.length) {
      const b0 = bytes[i++];
      if (b0 < 0x80) {
        result += String.fromCharCode(b0);
      } else if ((b0 & 0xE0) === 0xC0 && i < bytes.length) {
        const b1 = bytes[i++];
        const cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F);
        result += String.fromCharCode(cp);
      } else if ((b0 & 0xF0) === 0xE0 && i + 1 < bytes.length) {
        const b1 = bytes[i++];
        const b2 = bytes[i++];
        const cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F);
        result += String.fromCharCode(cp);
      } else if ((b0 & 0xF8) === 0xF0 && i + 2 < bytes.length) {
        const b1 = bytes[i++];
        const b2 = bytes[i++];
        const b3 = bytes[i++];
        const cp = ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F);
        const offset = cp - 0x10000;
        result += String.fromCharCode(0xD800 + (offset >> 10), 0xDC00 + (offset & 0x3FF));
      } else {
        result += '\uFFFD';
      }
    }
    return result;
  }
}

export class Base64Codec {
  private static readonly CHARS: string =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

  static encode(bytes: Uint8Array): string {
    let out = '';
    for (let i = 0; i < bytes.length; i += 3) {
      const b0 = bytes[i];
      const has1 = i + 1 < bytes.length;
      const has2 = i + 2 < bytes.length;
      const b1 = has1 ? bytes[i + 1] : 0;
      const b2 = has2 ? bytes[i + 2] : 0;
      const triple = (b0 << 16) | (b1 << 8) | b2;
      out += Base64Codec.CHARS.charAt((triple >> 18) & 0x3F);
      out += Base64Codec.CHARS.charAt((triple >> 12) & 0x3F);
      out += has1 ? Base64Codec.CHARS.charAt((triple >> 6) & 0x3F) : '=';
      out += has2 ? Base64Codec.CHARS.charAt(triple & 0x3F) : '=';
    }
    return out;
  }

  static decode(input: string): Uint8Array {
    const clean = input.replace(/[\r\n\s]/g, '').replace(/-/g, '+').replace(/_/g, '/');
    const out: number[] = [];
    for (let i = 0; i < clean.length; i += 4) {
      const c0 = Base64Codec.CHARS.indexOf(clean.charAt(i));
      const c1 = Base64Codec.CHARS.indexOf(clean.charAt(i + 1));
      const ch2 = clean.charAt(i + 2);
      const ch3 = clean.charAt(i + 3);
      const c2 = ch2 === '=' || ch2 === '' ? -1 : Base64Codec.CHARS.indexOf(ch2);
      const c3 = ch3 === '=' || ch3 === '' ? -1 : Base64Codec.CHARS.indexOf(ch3);
      if (c0 < 0 || c1 < 0) {
        break;
      }
      out.push(((c0 << 2) | (c1 >> 4)) & 0xFF);
      if (c2 >= 0) {
        out.push((((c1 & 0x0F) << 4) | (c2 >> 2)) & 0xFF);
        if (c3 >= 0) {
          out.push((((c2 & 0x03) << 6) | c3) & 0xFF);
        }
      }
    }
    return new Uint8Array(out);
  }
}

export class HexCodec {
  static encode(bytes: Uint8Array): string {
    const hexChars = '0123456789abcdef';
    let out = '';
    for (let i = 0; i < bytes.length; i++) {
      const v = bytes[i];
      out += hexChars.charAt((v >> 4) & 0x0F);
      out += hexChars.charAt(v & 0x0F);
    }
    return out;
  }

  static decode(hex: string): Uint8Array {
    const clean = hex.trim().replace(/^0x/i, '');
    const padded = clean.length % 2 === 1 ? '0' + clean : clean;
    const out = new Uint8Array(padded.length / 2);
    for (let i = 0; i < out.length; i++) {
      out[i] = parseInt(padded.substring(i * 2, i * 2 + 2), 16) & 0xFF;
    }
    return out;
  }
}

export class ProtobufField {
  fieldNumber: number;
  wireType: number;
  varintValue: bigint;
  fixed32Value: number;
  fixed64Value: bigint;
  bytesValue: Uint8Array;

  constructor(fieldNumber: number, wireType: number) {
    this.fieldNumber = fieldNumber;
    this.wireType = wireType;
    this.varintValue = 0n;
    this.fixed32Value = 0;
    this.fixed64Value = 0n;
    this.bytesValue = new Uint8Array(0);
  }

  asNumber(): number {
    if (this.wireType === 5) {
      return this.fixed32Value;
    }
    if (this.wireType === 1) {
      return Number(this.fixed64Value);
    }
    return Number(this.varintValue);
  }

  // Exact signed 32-bit int decode (prevents float64 precision loss on negative 10-byte protobuf int32 varints like client_sessionid)
  asInt32(): number {
    if (this.wireType === 5) {
      return this.fixed32Value | 0;
    }
    return Number(BigInt.asIntN(32, this.varintValue));
  }

  asFloat(): number {
    if (this.wireType === 5) {
      const buf = new ArrayBuffer(4);
      const view = new DataView(buf);
      view.setUint32(0, this.fixed32Value >>> 0, true);
      return view.getFloat32(0, true);
    }
    return this.asNumber();
  }

  asBigInt(): bigint {
    if (this.wireType === 1) {
      return this.fixed64Value;
    }
    return this.varintValue;
  }

  asBool(): boolean {
    return this.varintValue !== 0n;
  }

  asString(): string {
    return Utf8Codec.decode(this.bytesValue);
  }

  asBytes(): Uint8Array {
    return this.bytesValue;
  }
}

export class ProtobufWriter {
  private buf: number[] = [];

  private writeTag(fieldNumber: number, wireType: number): void {
    const tag = (BigInt(fieldNumber) << 3n) | BigInt(wireType & 0x07);
    this.writeRawVarint(tag);
  }

  private writeRawVarint(value: bigint): void {
    let v = value;
    if (v < 0n) {
      // Two's complement 64-bit representation for negative int32/int64
      v = BigInt.asUintN(64, v);
    }
    while (v >= 0x80n) {
      this.buf.push(Number((v & 0x7Fn) | 0x80n));
      v >>= 7n;
    }
    this.buf.push(Number(v & 0x7Fn));
  }

  writeUint32(fieldNumber: number, value: number): ProtobufWriter {
    this.writeTag(fieldNumber, 0);
    this.writeRawVarint(BigInt(value >>> 0));
    return this;
  }

  writeInt32(fieldNumber: number, value: number): ProtobufWriter {
    this.writeTag(fieldNumber, 0);
    this.writeRawVarint(BigInt(value | 0));
    return this;
  }

  writeUint64(fieldNumber: number, value: bigint): ProtobufWriter {
    this.writeTag(fieldNumber, 0);
    this.writeRawVarint(BigInt.asUintN(64, value));
    return this;
  }

  writeBool(fieldNumber: number, value: boolean): ProtobufWriter {
    this.writeTag(fieldNumber, 0);
    this.writeRawVarint(value ? 1n : 0n);
    return this;
  }

  writeFixed32(fieldNumber: number, value: number): ProtobufWriter {
    this.writeTag(fieldNumber, 5);
    const u = value >>> 0;
    this.buf.push(u & 0xFF);
    this.buf.push((u >>> 8) & 0xFF);
    this.buf.push((u >>> 16) & 0xFF);
    this.buf.push((u >>> 24) & 0xFF);
    return this;
  }

  writeFixed64(fieldNumber: number, value: bigint): ProtobufWriter {
    this.writeTag(fieldNumber, 1);
    let u = BigInt.asUintN(64, value);
    for (let i = 0; i < 8; i++) {
      this.buf.push(Number(u & 0xFFn));
      u >>= 8n;
    }
    return this;
  }

  writeBytes(fieldNumber: number, bytes: Uint8Array): ProtobufWriter {
    this.writeTag(fieldNumber, 2);
    this.writeRawVarint(BigInt(bytes.length));
    for (let i = 0; i < bytes.length; i++) {
      this.buf.push(bytes[i]);
    }
    return this;
  }

  writeString(fieldNumber: number, text: string): ProtobufWriter {
    const encoded = Utf8Codec.encode(text);
    return this.writeBytes(fieldNumber, encoded);
  }

  writeMessage(fieldNumber: number, nested: ProtobufWriter): ProtobufWriter {
    return this.writeBytes(fieldNumber, nested.finish());
  }

  finish(): Uint8Array {
    return new Uint8Array(this.buf);
  }
}

export class ProtobufReader {
  private readonly data: Uint8Array;
  private offset: number = 0;

  constructor(data: Uint8Array) {
    this.data = data;
  }

  private readVarint(): bigint {
    let result = 0n;
    let shift = 0n;
    while (this.offset < this.data.length) {
      const b = this.data[this.offset++];
      if (shift===63n && b>1) throw new Error('Protobuf varint overflow');
      result |= BigInt(b & 0x7F) << shift;
      if ((b & 0x80) === 0) {
        return result;
      }
      shift += 7n;
      if (shift > 70n) {
        throw new Error('Protobuf varint overflow');
      }
    }
    throw new Error('Unexpected EOF reading protobuf varint');
  }

  private readFixed32(): number {
    if (this.offset + 4 > this.data.length) {
      throw new Error('Unexpected EOF reading fixed32');
    }
    const v =
      (this.data[this.offset]) |
      (this.data[this.offset + 1] << 8) |
      (this.data[this.offset + 2] << 16) |
      (this.data[this.offset + 3] << 24);
    this.offset += 4;
    return v >>> 0;
  }

  private readFixed64(): bigint {
    if (this.offset + 8 > this.data.length) {
      throw new Error('Unexpected EOF reading fixed64');
    }
    let result = 0n;
    for (let i = 0; i < 8; i++) {
      result |= BigInt(this.data[this.offset + i]) << BigInt(i * 8);
    }
    this.offset += 8;
    return result;
  }

  readAllFields(): ProtobufField[] {
    const fields: ProtobufField[] = [];
    while (this.offset < this.data.length) {
      const tag = this.readVarint();
      if (tag<8n || tag>0xFFFFFFFFn) throw new Error('Invalid protobuf tag');
      const fieldNumber = Number(tag >> 3n);
      const wireType = Number(tag & 0x07n);
      const field = new ProtobufField(fieldNumber, wireType);
      if (wireType === 0) {
        field.varintValue = this.readVarint();
      } else if (wireType === 1) {
        field.fixed64Value = this.readFixed64();
      } else if (wireType === 2) {
        const len = Number(this.readVarint());
        if (this.offset + len > this.data.length) {
          throw new Error(`Unexpected EOF reading length-delimited field ${fieldNumber}`);
        }
        field.bytesValue = this.data.slice(this.offset, this.offset + len);
        this.offset += len;
      } else if (wireType === 5) {
        field.fixed32Value = this.readFixed32();
      } else {
        throw new Error(`Unsupported protobuf wireType ${wireType} at field ${fieldNumber}`);
      }
      fields.push(field);
    }
    return fields;
  }

  static findFirst(fields: ProtobufField[], fieldNumber: number): ProtobufField | null {
    for (let i = 0; i < fields.length; i++) {
      if (fields[i].fieldNumber === fieldNumber) {
        return fields[i];
      }
    }
    return null;
  }

  static findAll(fields: ProtobufField[], fieldNumber: number): ProtobufField[] {
    const matched: ProtobufField[] = [];
    for (let i = 0; i < fields.length; i++) {
      if (fields[i].fieldNumber === fieldNumber) {
        matched.push(fields[i]);
      }
    }
    return matched;
  }
}
