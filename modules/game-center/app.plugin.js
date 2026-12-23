const { AndroidConfig, withAndroidManifest, withStringsXml } = require('expo/config-plugins');

const APP_ID_META_NAME = 'com.google.android.gms.games.APP_ID';
const PROJECT_ID_STRING_NAME = 'game_services_project_id';
const LEADERBOARD_ID_STRING_NAME = 'daily_speed_leaderboard_id';

function normalizeOption(value) {
  return typeof value === 'string' ? value.trim() : '';
}

function resolveOptions(options = {}) {
  const appId = normalizeOption(options.playGamesAppId);
  const leaderboardId = normalizeOption(options.playGamesDailyLeaderboardId);

  if (!appId && !leaderboardId) {
    return { configured: false, appId: '', leaderboardId: '' };
  }
  if (!appId || !leaderboardId) {
    throw new Error(
      'PLAY_GAMES_APP_ID and PLAY_GAMES_DAILY_LEADERBOARD_ID must both be provided or both be omitted.',
    );
  }
  if (!/^\d+$/.test(appId)) {
    throw new Error('PLAY_GAMES_APP_ID must be a numeric Google Play Games project ID.');
  }
  return { configured: true, appId, leaderboardId };
}

function withGameCenterStrings(config, resolved) {
  return withStringsXml(config, (modConfig) => {
    let results = AndroidConfig.Strings.removeStringItem(
      PROJECT_ID_STRING_NAME,
      modConfig.modResults,
    );
    results = AndroidConfig.Strings.removeStringItem(LEADERBOARD_ID_STRING_NAME, results);

    if (resolved.configured) {
      results = AndroidConfig.Strings.setStringItem(
        [
          {
            $: { name: PROJECT_ID_STRING_NAME, translatable: 'false' },
            _: resolved.appId,
          },
          {
            $: { name: LEADERBOARD_ID_STRING_NAME, translatable: 'false' },
            _: resolved.leaderboardId,
          },
        ],
        results,
      );
    }

    modConfig.modResults = results;
    return modConfig;
  });
}

function withGameCenterManifest(config, resolved) {
  return withAndroidManifest(config, (modConfig) => {
    const mainApplication = AndroidConfig.Manifest.getMainApplicationOrThrow(modConfig.modResults);
    AndroidConfig.Manifest.removeMetaDataItemFromMainApplication(
      mainApplication,
      APP_ID_META_NAME,
    );

    if (resolved.configured) {
      AndroidConfig.Manifest.addMetaDataItemToMainApplication(
        mainApplication,
        APP_ID_META_NAME,
        `@string/${PROJECT_ID_STRING_NAME}`,
      );
    }

    return modConfig;
  });
}

module.exports = function withGameCenter(config, options = {}) {
  const resolved = resolveOptions(options);
  config = withGameCenterStrings(config, resolved);
  config = withGameCenterManifest(config, resolved);
  return config;
};
