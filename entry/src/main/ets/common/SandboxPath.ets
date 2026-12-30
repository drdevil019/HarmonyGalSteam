// Validate a relative path before joining it to a trusted app-specific directory.
// Never "repair" ambiguous paths: doing so can overwrite a different save.
export class SandboxPath {
  static relative(input: string): string {
    const name = input.replace(/\\/g, '/');
    if (/[:\x00-\x1f]/.test(name)) {
      throw new Error('Invalid characters in relative path');
    }
    const parts = name.split('/');
    for (let i = 0; i < parts.length; i++) {
      if (parts[i] === '' || parts[i] === '.' || parts[i] === '..') {
        throw new Error('Expected a sandbox-relative file path');
      }
    }
    return name;
  }

  static webAsset(raw: string): string {
    const path = raw.split('?')[0].split('#')[0];
    return SandboxPath.relative(path.length === 0 ? 'index.html' : decodeURIComponent(path));
  }
}
