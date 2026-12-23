const appJson = require('./app.json');

module.exports = ({ config }) => {
  const base = {
    ...appJson.expo,
    ...config,
  };
  const existingPlugins = Array.isArray(base.plugins) ? base.plugins : [];
  const filteredPlugins = existingPlugins.filter((entry) => {
    const name = Array.isArray(entry) ? entry[0] : entry;
    return name !== './modules/game-center/app.plugin.js';
  });

  return {
    ...base,
    plugins: [
      ...filteredPlugins,
      [
        './modules/game-center/app.plugin.js',
        {
          playGamesAppId: process.env.PLAY_GAMES_APP_ID ?? '',
          playGamesDailyLeaderboardId: process.env.PLAY_GAMES_DAILY_LEADERBOARD_ID ?? '',
        },
      ],
    ],
  };
};
