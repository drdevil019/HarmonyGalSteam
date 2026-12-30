// Valve KeyValues (Text VDF & Binary VDF) Parser in Strict ArkTS
// Used for Steam PICSProductInfo (depots, ufs savefiles, config) and remotecache.vdf

import { Utf8Codec } from './ProtobufCodec';

export class VdfNode {
  key: string;
  stringValue: string | null;
  children: Map<string, VdfNode>;

  constructor(key: string, stringValue: string | null = null) {
    this.key = key;
    this.stringValue = stringValue;
    this.children = new Map<string, VdfNode>();
  }

  isObject(): boolean {
    return this.stringValue === null;
  }

  getChild(name: string): VdfNode | null {
    const direct = this.children.get(name);
    if (direct !== undefined) {
      return direct;
    }
    const lower = name.toLowerCase();
    const entries = Array.from(this.children.entries());
    for (let i = 0; i < entries.length; i++) {
      if (entries[i][0].toLowerCase() === lower) {
        return entries[i][1];
      }
    }
    return null;
  }

  getString(name: string, fallback: string = ''): string {
    const child = this.getChild(name);
    if (child !== null && child.stringValue !== null) {
      return child.stringValue;
    }
    return fallback;
  }

  getPath(path: string[]): VdfNode | null {
    let cur: VdfNode | null = this;
    for (let i = 0; i < path.length; i++) {
      if (cur === null) {
        return null;
      }
      cur = cur.getChild(path[i]);
    }
    return cur;
  }

  childList(): VdfNode[] {
    return Array.from(this.children.values());
  }
}

export class VdfParser {
  private readonly text: string;
  private pos: number = 0;

  private constructor(text: string) {
    this.text = text;
  }

  static parseText(vdfText: string): VdfNode {
    const parser = new VdfParser(vdfText);
    const root = new VdfNode('root');
    parser.parseObjectBody(root, false);
    return root;
  }

  private skipWhitespaceAndComments(): void {
    while (this.pos < this.text.length) {
      const ch = this.text.charAt(this.pos);
      if (ch === ' ' || ch === '\t' || ch === '\r' || ch === '\n') {
        this.pos++;
      } else if (ch === '/' && this.pos + 1 < this.text.length && this.text.charAt(this.pos + 1) === '/') {
        this.pos += 2;
        while (this.pos < this.text.length && this.text.charAt(this.pos) !== '\n') {
          this.pos++;
        }
      } else {
        break;
      }
    }
  }

  private readToken(): string | null {
    this.skipWhitespaceAndComments();
    if (this.pos >= this.text.length) {
      return null;
    }
    const ch = this.text.charAt(this.pos);
    if (ch === '{' || ch === '}') {
      this.pos++;
      return ch;
    }
    if (ch === '"') {
      this.pos++;
      let value = '';
      while (this.pos < this.text.length) {
        const c = this.text.charAt(this.pos++);
        if (c === '\\' && this.pos < this.text.length) {
          const esc = this.text.charAt(this.pos++);
          if (esc === 'n') {
            value += '\n';
          } else if (esc === 't') {
            value += '\t';
          } else if (esc === 'r') {
            value += '\r';
          } else {
            value += esc;
          }
        } else if (c === '"') {
          return value;
        } else {
          value += c;
        }
      }
      return value;
    }
    // Unquoted token
    let token = '';
    while (this.pos < this.text.length) {
      const c = this.text.charAt(this.pos);
      if (c === ' ' || c === '\t' || c === '\r' || c === '\n' || c === '{' || c === '}' || c === '"') {
        break;
      }
      token += c;
      this.pos++;
    }
    return token;
  }

  private parseObjectBody(parent: VdfNode, expectClosingBrace: boolean): void {
    while (true) {
      const key = this.readToken();
      if (key === null) {
        return;
      }
      if (key === '}') {
        if (expectClosingBrace) {
          return;
        }
        continue;
      }
      const next = this.readToken();
      if (next === null) {
        return;
      }
      if (next === '{') {
        const childObj = new VdfNode(key, null);
        this.parseObjectBody(childObj, true);
        parent.children.set(key, childObj);
      } else {
        const leaf = new VdfNode(key, next);
        parent.children.set(key, leaf);
      }
    }
  }

  // Binary VDF parser (Valve Type tags: 0=None/Object, 1=String, 2=Int32, 3=Float32, 7=UInt64, 8=End)
  static parseBinary(data: Uint8Array): VdfNode {
    const root = new VdfNode('root');
    const state: number[] = [0]; // mutable offset box
    VdfParser.parseBinaryObject(data, state, root);
    return root;
  }

  private static readCString(data: Uint8Array, state: number[]): string {
    const start = state[0];
    let end = start;
    while (end < data.length && data[end] !== 0) {
      end++;
    }
    state[0] = end < data.length ? end + 1 : end;
    return Utf8Codec.decode(data.slice(start, end));
  }

  private static parseBinaryObject(data: Uint8Array, state: number[], parent: VdfNode): void {
    while (state[0] < data.length) {
      const typeTag = data[state[0]++];
      if (typeTag === 8) {
        return;
      }
      const key = VdfParser.readCString(data, state);
      if (typeTag === 0) {
        const child = new VdfNode(key, null);
        VdfParser.parseBinaryObject(data, state, child);
        parent.children.set(key, child);
      } else if (typeTag === 1) {
        const val = VdfParser.readCString(data, state);
        parent.children.set(key, new VdfNode(key, val));
      } else if (typeTag === 2 || typeTag === 3) {
        if (state[0] + 4 > data.length) {
          return;
        }
        const i = state[0];
        const num = (data[i]) | (data[i + 1] << 8) | (data[i + 2] << 16) | (data[i + 3] << 24);
        state[0] += 4;
        parent.children.set(key, new VdfNode(key, String(num)));
      } else if (typeTag === 7) {
        if (state[0] + 8 > data.length) {
          return;
        }
        let u64 = 0n;
        for (let b = 0; b < 8; b++) {
          u64 |= BigInt(data[state[0] + b]) << BigInt(b * 8);
        }
        state[0] += 8;
        parent.children.set(key, new VdfNode(key, u64.toString()));
      } else {
        return;
      }
    }
  }
}
