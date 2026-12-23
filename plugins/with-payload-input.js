const { withAppBuildGradle } = require('expo/config-plugins');

// React Native's bundle task only watches code files, so a build with nothing
// changed but payload.json would reuse the old puzzle page.
const RULE = `
tasks.matching { it.name.startsWith("createBundle") }.configureEach {
    inputs.file("$projectRoot/payload.json")
}
`;

module.exports = (config) =>
  withAppBuildGradle(config, (modConfig) => {
    if (!modConfig.modResults.contents.includes(RULE)) {
      modConfig.modResults.contents += RULE;
    }
    return modConfig;
  });
