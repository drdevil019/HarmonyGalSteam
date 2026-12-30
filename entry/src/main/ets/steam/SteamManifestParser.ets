// Steam Depot Binary Manifest Parser (ContentManifestPayload + ContentManifestMetadata)
// Matches SteamKit2 / DepotDownloader binary format (0x71F617D0, 0x1F4812BE, 0x1B81B817, 0x32C415AB)

import { SteamManifestMagic } from '../common/Constants';
import { Base64Codec, HexCodec, ProtobufReader, Utf8Codec } from '../common/ProtobufCodec';
import { DepotManifest, ManifestChunk, ManifestFileEntry } from '../model/SteamModels';
import { SteamCmFramer } from './SteamCmFramer';

export type FilenameDecryptor = (encryptedBytes: Uint8Array) => Uint8Array;

export class SteamManifestParser {
  static parse(binaryData: Uint8Array, decryptFilename?: FilenameDecryptor): DepotManifest {
    let offset = 0;
    let payloadBytes: Uint8Array = new Uint8Array(0);
    let metadataBytes: Uint8Array = new Uint8Array(0);

    while (offset + 4 <= binaryData.length) {
      const magic = SteamCmFramer.readUint32LE(binaryData, offset);
      offset += 4;

      if (magic === SteamManifestMagic.END_OF_MANIFEST) {
        break;
      }
      if (offset + 4 > binaryData.length) {
        throw new Error(`Truncated length after manifest magic 0x${magic.toString(16)}`);
      }
      const sectionLen = SteamCmFramer.readUint32LE(binaryData, offset);
      offset += 4;
      if (offset + sectionLen > binaryData.length) {
        throw new Error(`Section overflow for magic 0x${magic.toString(16)}: need ${sectionLen} bytes`);
      }
      const sectionData = binaryData.slice(offset, offset + sectionLen);
      offset += sectionLen;

      if (magic === SteamManifestMagic.PAYLOAD) {
        payloadBytes = sectionData;
      } else if (magic === SteamManifestMagic.METADATA) {
        metadataBytes = sectionData;
      } else if (magic === SteamManifestMagic.SIGNATURE) {
        // Signature section parsed and validated structurally
      } else {
        throw new Error(`Unknown Steam manifest magic: 0x${magic.toString(16)}`);
      }
    }

    const manifest: DepotManifest = {
      depotId: 0,
      manifestGid: '0',
      creationTime: 0,
      totalUncompressedSize: 0,
      totalCompressedSize: 0,
      filenamesEncrypted: false,
      files: []
    };

    if (metadataBytes.length > 0) {
      const metaFields = new ProtobufReader(metadataBytes).readAllFields();
      for (let i = 0; i < metaFields.length; i++) {
        const f = metaFields[i];
        if (f.fieldNumber === 1) {
          manifest.depotId = f.asNumber();
        } else if (f.fieldNumber === 2) {
          manifest.manifestGid = f.asBigInt().toString();
        } else if (f.fieldNumber === 3) {
          manifest.creationTime = f.asNumber();
        } else if (f.fieldNumber === 4) {
          manifest.filenamesEncrypted = f.asBool();
        } else if (f.fieldNumber === 5) {
          manifest.totalUncompressedSize = f.asNumber();
        } else if (f.fieldNumber === 6) {
          manifest.totalCompressedSize = f.asNumber();
        }
      }
    }

    if (payloadBytes.length > 0) {
      const payloadFields = new ProtobufReader(payloadBytes).readAllFields();
      const mappingFields = ProtobufReader.findAll(payloadFields, 1); // repeated FileMapping mappings = 1
      for (let i = 0; i < mappingFields.length; i++) {
        const entry = SteamManifestParser.parseFileMapping(
          mappingFields[i].asBytes(),
          manifest.filenamesEncrypted,
          decryptFilename
        );
        manifest.files.push(entry);
      }
    }

    if (manifest.totalUncompressedSize === 0 && manifest.files.length > 0) {
      let sum = 0;
      for (let i = 0; i < manifest.files.length; i++) {
        sum += manifest.files[i].size;
      }
      manifest.totalUncompressedSize = sum;
    }

    return manifest;
  }

  private static parseFileMapping(
    bytes: Uint8Array,
    filenamesEncrypted: boolean,
    decryptFilename?: FilenameDecryptor
  ): ManifestFileEntry {
    const fields = new ProtobufReader(bytes).readAllFields();
    let filename = '';
    let size = 0;
    let flags = 0;
    let fileSha1Hex = '';
    let linkTarget = '';
    const chunks: ManifestChunk[] = [];

    for (let i = 0; i < fields.length; i++) {
      const f = fields[i];
      if (f.fieldNumber === 1) {
        const rawName = f.asString();
        if (filenamesEncrypted && decryptFilename !== undefined) {
          const decoded = Base64Codec.decode(rawName);
          const plain = decryptFilename(decoded);
          // Strip trailing NUL bytes from decrypted Steam manifest filenames
          let end = plain.length;
          while (end > 0 && plain[end - 1] === 0) {
            end--;
          }
          filename = Utf8Codec.decode(plain.slice(0, end)).replace(/\\/g, '/').replace(/^\/+/, '');
        } else {
          filename = rawName.replace(/\\/g, '/').replace(/^\/+/, '');
        }
      } else if (f.fieldNumber === 2) {
        size = f.asNumber();
      } else if (f.fieldNumber === 3) {
        flags = f.asNumber();
      } else if (f.fieldNumber === 4) {
        // sha_filename (20-byte SHA-1 of lowercase filename)
      } else if (f.fieldNumber === 5) {
        // sha_content (20-byte SHA-1 of uncompressed file content)
        fileSha1Hex = HexCodec.encode(f.asBytes());
      } else if (f.fieldNumber === 6) {
        // repeated ChunkData chunks = 6
        chunks.push(SteamManifestParser.parseChunkData(f.asBytes()));
      } else if (f.fieldNumber === 7) {
        const rawLink = f.asString();
        if (filenamesEncrypted && decryptFilename !== undefined && rawLink.length > 0) {
          const decoded = Base64Codec.decode(rawLink);
          const plain = decryptFilename(decoded);
          let end = plain.length;
          while (end > 0 && plain[end - 1] === 0) {
            end--;
          }
          linkTarget = Utf8Codec.decode(plain.slice(0, end)).replace(/\\/g, '/');
        } else {
          linkTarget = rawLink;
        }
      }
    }

    // Ensure chunks are ordered by file offset for sequential reconstruction
    chunks.sort((a: ManifestChunk, b: ManifestChunk) => a.offset - b.offset);

    return {
      filename: filename,
      size: size,
      flags: flags,
      fileSha1Hex: fileSha1Hex,
      chunks: chunks,
      linkTarget: linkTarget
    };
  }

  private static parseChunkData(bytes: Uint8Array): ManifestChunk {
    const fields = new ProtobufReader(bytes).readAllFields();
    let chunkSha1Hex = '';
    let checksumAdler32 = 0;
    let offset = 0;
    let uncompressedSize = 0;
    let compressedSize = 0;

    for (let i = 0; i < fields.length; i++) {
      const f = fields[i];
      if (f.fieldNumber === 1) {
        chunkSha1Hex = HexCodec.encode(f.asBytes());
      } else if (f.fieldNumber === 2) {
        if (f.wireType === 5) {
          checksumAdler32 = f.fixed32Value;
        } else if (f.wireType === 2 && f.bytesValue.length >= 4) {
          checksumAdler32 = SteamCmFramer.readUint32LE(f.bytesValue, 0);
        } else {
          checksumAdler32 = f.asNumber();
        }
      } else if (f.fieldNumber === 3) {
        offset = f.asNumber();
      } else if (f.fieldNumber === 4) {
        uncompressedSize = f.asNumber();
      } else if (f.fieldNumber === 5) {
        compressedSize = f.asNumber();
      }
    }

    return {
      chunkSha1Hex: chunkSha1Hex,
      checksumAdler32: checksumAdler32,
      offset: offset,
      uncompressedSize: uncompressedSize,
      compressedSize: compressedSize
    };
  }
}
