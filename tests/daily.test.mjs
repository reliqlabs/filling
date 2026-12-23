import assert from 'node:assert/strict';
import test from 'node:test';

import { dailyDate, matchesAttempt, parsePuzzleMessage } from '../src/daily.ts';

function pageDailyDate(nowMs) {
  return new Date(nowMs - 25_200_000).toISOString().slice(0, 10);
}

test('dailyDate enforces fixed 07:00 UTC boundary across standard, DST, and leap-year dates', () => {
  const vectors = [
    ['2026-11-08T06:59:59.999Z', '2026-11-07'],
    ['2026-11-08T07:00:00.000Z', '2026-11-08'],
    ['2026-03-08T06:59:59.999Z', '2026-03-07'],
    ['2026-03-08T07:00:00.000Z', '2026-03-08'],
    ['2024-02-29T06:59:59.999Z', '2024-02-28'],
    ['2024-02-29T07:00:00.000Z', '2024-02-29'],
    ['2024-03-01T06:59:59.999Z', '2024-02-29'],
    ['2024-03-01T07:00:00.000Z', '2024-03-01'],
    ['2027-01-01T06:59:59.999Z', '2026-12-31'],
    ['2027-01-01T07:00:00.000Z', '2027-01-01'],
  ];

  for (const [iso, expected] of vectors) {
    const ms = Date.parse(iso);
    assert.equal(dailyDate(ms), expected, `host dailyDate mismatch for ${iso}`);
    assert.equal(pageDailyDate(ms), expected, `page dailyDate mismatch for ${iso}`);
  }
});

test('parsePuzzleMessage accepts valid messages and boundary centisecond completions', () => {
  const started = parsePuzzleMessage(
    JSON.stringify({
      type: 'daily-started',
      attemptId: 1,
      date: '2024-02-29',
      gameId: '13x9#filling-daily-v1-2024-02-29',
    }),
  );
  assert.deepEqual(started, {
    type: 'daily-started',
    attemptId: 1,
    date: '2024-02-29',
    gameId: '13x9#filling-daily-v1-2024-02-29',
  });

  const ended = parsePuzzleMessage(
    JSON.stringify({
      type: 'daily-ended',
      attemptId: 2,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
    }),
  );
  assert.deepEqual(ended, {
    type: 'daily-ended',
    attemptId: 2,
    date: '2026-11-08',
    gameId: '13x9#filling-daily-v1-2026-11-08',
  });

  const minCompleted = parsePuzzleMessage(
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 3,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: 10,
      assisted: false,
    }),
  );
  assert.deepEqual(minCompleted, {
    type: 'daily-completed',
    attemptId: 3,
    date: '2026-11-08',
    gameId: '13x9#filling-daily-v1-2026-11-08',
    elapsedMs: 10,
    assisted: false,
  });

  const maxCompleted = parsePuzzleMessage(
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 4,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: 86_399_990,
      assisted: true,
    }),
  );
  assert.deepEqual(maxCompleted, {
    type: 'daily-completed',
    attemptId: 4,
    date: '2026-11-08',
    gameId: '13x9#filling-daily-v1-2026-11-08',
    elapsedMs: 86_399_990,
    assisted: true,
  });

  assert.deepEqual(
    parsePuzzleMessage(JSON.stringify({ type: 'daily-error', date: '2026-11-08' })),
    { type: 'daily-error', date: '2026-11-08' },
  );
  assert.deepEqual(parsePuzzleMessage(JSON.stringify({ type: 'show-leaderboard' })), {
    type: 'show-leaderboard',
  });
});

test('parsePuzzleMessage rejects malformed objects, impossible dates, and invalid completion fields', () => {
  const invalidPayloads = [
    '',
    'null',
    '[]',
    '123',
    '"daily-completed"',
    '{bad json',
    JSON.stringify({ type: 'unknown-event' }),
    JSON.stringify({ type: 'daily-error', date: '2026-02-29' }),
    JSON.stringify({ type: 'daily-error', date: '2026-13-01' }),
    JSON.stringify({ type: 'daily-error', date: '2026-11-8' }),
    JSON.stringify({
      type: 'daily-started',
      attemptId: 0,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
    }),
    JSON.stringify({
      type: 'daily-started',
      attemptId: 1.5,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
    }),
    JSON.stringify({
      type: 'daily-started',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-07',
    }),
    JSON.stringify({
      type: 'daily-started',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '9x9#filling-daily-v1-2026-11-08',
    }),
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: 0,
      assisted: false,
    }),
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: 86_399_999,
      assisted: false,
    }),
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: 86_400_000,
      assisted: false,
    }),
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: 66_035,
      assisted: false,
    }),
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: '66030',
      assisted: false,
    }),
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: 66_030,
      assisted: 'false',
    }),
    JSON.stringify({
      type: 'daily-completed',
      attemptId: 1,
      date: '2026-11-08',
      gameId: '13x9#filling-daily-v1-2026-11-08',
      elapsedMs: 66_030,
    }),
  ];

  for (const payload of invalidPayloads) {
    assert.equal(parsePuzzleMessage(payload), null, `expected null for ${payload}`);
  }
});

test('matchesAttempt requires exact attemptId, date, and gameId match', () => {
  const active = {
    attemptId: 2,
    date: '2026-11-08',
    gameId: '13x9#filling-daily-v1-2026-11-08',
  };

  assert.equal(matchesAttempt(null, active), false);
  assert.equal(matchesAttempt(active, { ...active }), true);
  assert.equal(matchesAttempt(active, { ...active, attemptId: 1 }), false);
  assert.equal(matchesAttempt(active, { ...active, date: '2026-11-07' }), false);
  assert.equal(
    matchesAttempt(active, { ...active, gameId: '13x9#filling-daily-v1-2026-11-07' }),
    false,
  );
});
