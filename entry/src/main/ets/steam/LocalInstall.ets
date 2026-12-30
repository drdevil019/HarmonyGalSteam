import { FileUtils } from '../common/FileUtils';

interface InstallState {
  complete: boolean;
  size: number;
}

// Keep simulated downloads separate, and never expose a partial depot as playable.
export class LocalInstall {
  private static readonly STATE: string = '.harmonygal_install.json';

  static directory(base: string, appId: number, demo: boolean): string {
    return `${base}/${demo ? 'demo_games' : 'games'}/${appId}`;
  }

  static record(dir: string, complete: boolean, size: number): void {
    const state: InstallState = { complete: complete, size: size };
    FileUtils.writeTextAtomic(`${dir}/${LocalInstall.STATE}`, JSON.stringify(state));
  }

  static inspect(dir: string): [boolean, string, number] {
    const statePath = `${dir}/${LocalInstall.STATE}`;
    if (FileUtils.exists(statePath)) {
      try {
        const state = JSON.parse(FileUtils.readText(statePath)) as InstallState;
        if (state.complete === true && Number.isSafeInteger(state.size) && state.size > 0) {
          return [true, dir, state.size];
        }
      } catch (_err) {
        // A broken record must not fall through to legacy directory discovery.
      }
      return [false, '', 0];
    }
    // Older builds and manually imported folders have no completion record.
    const files = FileUtils.listFilesRecursive(dir);
    let size = 0;
    for (let i = 0; i < files.length; i++) {
      const file = files[i];
      if (!file.relativePath.startsWith('.harmonygal_') && !/\.tmp_\d+(_\d+)?$/.test(file.relativePath)) {
        size += file.size;
      }
    }
    return size > 0 ? [true, dir, size] : [false, '', 0];
  }
}
