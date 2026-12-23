export type DailyIdentity = {
  attemptId: number;
  date: string;
  gameId: string;
};

export type PuzzleMessage =
  | ({ type: 'daily-started' } & DailyIdentity)
  | ({ type: 'daily-ended' } & DailyIdentity)
  | ({ type: 'daily-completed'; elapsedMs: number; assisted: boolean } & DailyIdentity)
  | { type: 'daily-error'; date: string }
  | { type: 'show-leaderboard' };

const DAILY_RESET_OFFSET_MS = 25_200_000;
const DAILY_MAX_ELAPSED_MS = 86_400_000;
const DAILY_GAME_PREFIX = '13x9#filling-daily-v1-';
const DATE_PATTERN = /^\d{4}-\d{2}-\d{2}$/;

export function dailyDate(nowMs: number): string {
  return new Date(nowMs - DAILY_RESET_OFFSET_MS).toISOString().slice(0, 10);
}

function isValidCalendarDate(value: unknown): value is string {
  if (typeof value !== 'string' || !DATE_PATTERN.test(value)) {
    return false;
  }
  const parsed = Date.parse(value + 'T00:00:00.000Z');
  return Number.isFinite(parsed) && new Date(parsed).toISOString().slice(0, 10) === value;
}

function parseIdentity(record: Record<string, unknown>): DailyIdentity | null {
  const { attemptId, date, gameId } = record;
  if (
    typeof attemptId !== 'number' ||
    !Number.isSafeInteger(attemptId) ||
    attemptId < 1 ||
    !isValidCalendarDate(date) ||
    typeof gameId !== 'string' ||
    gameId !== DAILY_GAME_PREFIX + date
  ) {
    return null;
  }
  return { attemptId, date, gameId };
}

export function matchesAttempt(active: DailyIdentity | null, message: DailyIdentity): boolean {
  if (!active) {
    return false;
  }
  return (
    active.attemptId === message.attemptId &&
    active.date === message.date &&
    active.gameId === message.gameId
  );
}

export function parsePuzzleMessage(data: string): PuzzleMessage | null {
  if (typeof data !== 'string') {
    return null;
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(data);
  } catch {
    return null;
  }
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
    return null;
  }
  const record = parsed as Record<string, unknown>;
  switch (record.type) {
    case 'show-leaderboard':
      return { type: 'show-leaderboard' };
    case 'daily-error':
      if (!isValidCalendarDate(record.date)) {
        return null;
      }
      return { type: 'daily-error', date: record.date };
    case 'daily-started': {
      const identity = parseIdentity(record);
      return identity ? { type: 'daily-started', ...identity } : null;
    }
    case 'daily-ended': {
      const identity = parseIdentity(record);
      return identity ? { type: 'daily-ended', ...identity } : null;
    }
    case 'daily-completed': {
      const identity = parseIdentity(record);
      const { elapsedMs, assisted } = record;
      if (
        !identity ||
        typeof elapsedMs !== 'number' ||
        !Number.isSafeInteger(elapsedMs) ||
        elapsedMs < 1 ||
        elapsedMs >= DAILY_MAX_ELAPSED_MS ||
        elapsedMs % 10 !== 0 ||
        typeof assisted !== 'boolean'
      ) {
        return null;
      }
      return {
        type: 'daily-completed',
        ...identity,
        elapsedMs,
        assisted,
      };
    }
    default:
      return null;
  }
}
