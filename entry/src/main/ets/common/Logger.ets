import { hilog } from '@kit.PerformanceAnalysisKit';

export interface DiagnosticLogEntry {
  timestamp: number;
  level: string;
  tag: string;
  message: string;
}

const DOMAIN: number = 0x4741; // 'GA' for GalSteam
const MAX_RING_ENTRIES: number = 300;

export class Logger {
  private static ringBuffer: DiagnosticLogEntry[] = [];

  // Safely format HarmonyOS BusinessError ({ code, message }), Error, or plain values without "[object Object]"
  static formatError(err: Object | Error | string | number | null | undefined): string {
    if (err === null || err === undefined) {
      return 'Unknown error';
    }
    if (typeof err === 'string' || typeof err === 'number') {
      return String(err);
    }
    if (err instanceof Error) {
      return err.message.length > 0 ? err.message : err.name;
    }
    try {
      const json = JSON.stringify(err);
      if (json && json !== '{}') {
        return json;
      }
    } catch (_e) {
      // ignore stringify error
    }
    return String(err);
  }

  private static push(level: string, tag: string, message: string): void {
    Logger.ringBuffer.push({
      timestamp: Date.now(),
      level: level,
      tag: tag,
      message: message
    });
    if (Logger.ringBuffer.length > MAX_RING_ENTRIES) {
      Logger.ringBuffer.shift();
    }
  }

  static info(tag: string, message: string): void {
    Logger.push('INFO', tag, message);
    hilog.info(DOMAIN, tag, '%{public}s', message);
  }

  static warn(tag: string, message: string): void {
    Logger.push('WARN', tag, message);
    hilog.warn(DOMAIN, tag, '%{public}s', message);
  }

  static error(tag: string, message: string): void {
    Logger.push('ERROR', tag, message);
    hilog.error(DOMAIN, tag, '%{public}s', message);
  }

  static debug(tag: string, message: string): void {
    Logger.push('DEBUG', tag, message);
    hilog.debug(DOMAIN, tag, '%{public}s', message);
  }

  static getRecentLogs(limit: number = 100): DiagnosticLogEntry[] {
    if (limit >= Logger.ringBuffer.length) {
      return Logger.ringBuffer.slice();
    }
    return Logger.ringBuffer.slice(Logger.ringBuffer.length - limit);
  }

  static clear(): void {
    Logger.ringBuffer = [];
  }
}
