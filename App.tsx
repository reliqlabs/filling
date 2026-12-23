import { useCallback, useEffect, useRef, useState } from 'react';
import { Alert, Platform, StyleSheet, View } from 'react-native';
import { SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';
import { WebView, type WebViewMessageEvent } from 'react-native-webview';
import { StatusBar } from 'expo-status-bar';

import GameCenter from './modules/game-center/src/GameCenterModule';
import payload from './payload.json';
import {
  dailyDate,
  matchesAttempt,
  parsePuzzleMessage,
  type DailyIdentity,
} from './src/daily';

// The page needs a real origin for localStorage. This one is never fetched.
const PAGE_URL = 'https://filling.invalid/';
const PAGE_SOURCE = { html: payload.html, baseUrl: PAGE_URL };

// Off for 1.0. To turn on, also remove "leaderboard" from `omit` in tools/build-payload.sh.
const LEADERBOARDS_ENABLED: boolean = false;

function formatTime(milliseconds: number) {
  const hundredths = Math.floor(milliseconds / 10);
  const minutes = Math.floor(hundredths / 6000);
  const seconds = Math.floor(hundredths / 100) % 60;
  const centis = hundredths % 100;
  return (
    minutes +
    ':' +
    seconds.toString().padStart(2, '0') +
    '.' +
    centis.toString().padStart(2, '0')
  );
}

function formatLeaderboardError(error: unknown): string {
  console.warn('Daily leaderboard operation failed', error);
  const code =
    typeof error === 'object' && error !== null && 'code' in error && typeof error.code === 'string'
      ? error.code
      : '';
  switch (code) {
    case 'ERR_DAILY_EXPIRED':
      return "Daily challenge expired. Start today's run.";
    case 'ERR_DAILY_AUTH':
      return Platform.OS === 'ios'
        ? 'Sign in to Game Center in Settings.'
        : 'Sign in to Google Play Games to use leaderboards.';
    case 'ERR_DAILY_CONFIG':
      return 'Daily leaderboard is not configured for this build.';
    case 'ERR_DAILY_SCORE':
      return 'Completion time could not be submitted.';
    case 'ERR_DAILY_UI':
      return 'Leaderboard screen could not be presented.';
    default:
      if (error instanceof Error && error.message) {
        if (error.message.includes("Daily challenge expired. Start today's run.")) {
          return "Daily challenge expired. Start today's run.";
        }
        if (error.message.includes('Sign in to Game Center in Settings.')) {
          return 'Sign in to Game Center in Settings.';
        }
        return error.message;
      }
      return 'Leaderboard service is unavailable.';
  }
}

export default function App() {
  const activeAttemptRef = useRef<DailyIdentity | null>(null);
  const [pageKey, setPageKey] = useState(0);

  // A dead web process leaves a blank or frozen view; a new WebView restores the saved game.
  const remountPage = useCallback(() => setPageKey((key) => key + 1), []);

  useEffect(() => {
    if (
      LEADERBOARDS_ENABLED &&
      (Platform.OS === 'ios' || Platform.OS === 'android') &&
      GameCenter
    ) {
      void GameCenter.authenticate().catch((error) => {
        console.warn('Leaderboard authentication failed', error);
      });
    }
  }, []);

  const handleLoadStart = useCallback(() => {
    activeAttemptRef.current = null;
  }, []);

  const handleMessage = useCallback((event: WebViewMessageEvent) => {
    const message = parsePuzzleMessage(event.nativeEvent.data);
    if (!message) return;

    if (message.type === 'daily-started') {
      activeAttemptRef.current = {
        attemptId: message.attemptId,
        date: message.date,
        gameId: message.gameId,
      };
      return;
    }

    if (message.type === 'daily-ended') {
      if (matchesAttempt(activeAttemptRef.current, message)) {
        activeAttemptRef.current = null;
      }
      return;
    }

    if (message.type === 'daily-error') {
      activeAttemptRef.current = null;
      Alert.alert('Daily challenge unavailable', 'Could not generate daily challenge.');
      return;
    }

    if (message.type === 'show-leaderboard') {
      if (!GameCenter) {
        Alert.alert('Leaderboard unavailable', 'Leaderboards are unavailable on this device.');
        return;
      }
      void GameCenter.showLeaderboard().catch((error) => {
        Alert.alert('Leaderboard unavailable', formatLeaderboardError(error));
      });
      return;
    }

    if (message.type === 'daily-completed') {
      if (!matchesAttempt(activeAttemptRef.current, message)) {
        return;
      }
      activeAttemptRef.current = null;

      const time = formatTime(message.elapsedMs);
      if (!LEADERBOARDS_ENABLED) {
        Alert.alert('Daily challenge complete', message.assisted ? time + ' · Assisted' : time);
        return;
      }
      if (message.assisted) {
        Alert.alert('Daily challenge complete', time + ' · Assisted. Not submitted.');
        return;
      }
      if (dailyDate(Date.now()) !== message.date) {
        Alert.alert(
          'Score not submitted',
          time + " · Daily challenge expired. Start today's run.",
        );
        return;
      }
      if (!GameCenter) {
        Alert.alert(
          'Score not submitted',
          time + ' · Leaderboards are unavailable on this device.',
        );
        return;
      }
      void GameCenter.submitDailyTime(message.elapsedMs, message.date)
        .then(() => {
          Alert.alert('Daily challenge complete', time + ' · Score submitted');
        })
        .catch((error) => {
          Alert.alert('Score not submitted', time + ' · ' + formatLeaderboardError(error));
        });
    }
  }, []);

  return (
    <SafeAreaProvider>
      <StatusBar style="dark" />
      <SafeAreaView style={styles.safeArea}>
        <View style={styles.container}>
          <WebView
            key={pageKey}
            style={styles.webview}
            source={PAGE_SOURCE}
            originWhitelist={['*']}
            scrollEnabled={false}
            bounces={false}
            overScrollMode="never"
            onLoadStart={handleLoadStart}
            onMessage={handleMessage}
            onContentProcessDidTerminate={remountPage}
            onRenderProcessGone={remountPage}
            onShouldStartLoadWithRequest={(request) =>
              request.url === PAGE_URL ||
              request.url === 'about:blank' ||
              request.url.startsWith('data:')
            }
            setSupportMultipleWindows={false}
            androidLayerType="hardware"
            menuItems={[]}
            allowsLinkPreview={false}
          />
        </View>
      </SafeAreaView>
    </SafeAreaProvider>
  );
}

const styles = StyleSheet.create({
  safeArea: {
    flex: 1,
    backgroundColor: '#fff',
  },
  container: {
    flex: 1,
  },
  webview: {
    flex: 1,
    backgroundColor: '#fff',
  },
});
