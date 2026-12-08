// The app's MyGo configuration. LOFU_DEV=1 builds "lofu dev"
// (app.lofu.reader.dev), which installs beside the release instead of
// replacing it, signed for development with LOFU_IOS_TEAM's profile.
const dev = process.env.LOFU_DEV === "1";
const team = process.env.LOFU_IOS_TEAM;

export default {
  name: dev ? "lofu dev" : "lofu",
  slug: dev ? "lofu-dev" : "lofu",
  identifier: dev ? "app.lofu.reader.dev" : "app.lofu.reader",
  version: "2.0.0",
  copyright: "© 2026 lofu",
  out: "build",
  icon: "../../design/logo/logo.png",
  ios: {
    minimumSystemVersion: "17.0",
    ...(team ? { team } : {}),
    ...(dev ? { distribution: "development" } : {}),
  },
  macos: {
    minimumSystemVersion: "13.0",
  },
};
