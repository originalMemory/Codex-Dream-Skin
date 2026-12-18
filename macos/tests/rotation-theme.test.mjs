import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { serializeThemePreferences, themePreferencesPath } from "../assets/theme-preferences.mjs";

const root = fileURLToPath(new URL("../", import.meta.url));
const id = "wallpaper-rotation";
const readJSON = (file) => JSON.parse(fs.readFileSync(file, "utf8"));

test("rotation changes the wallpaper while retaining one saved theme and its appearance", (t) => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "dream-skin-rotation-"));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const preferences = themePreferencesPath("darwin", {}, home);
  const state = path.dirname(preferences);
  const images = path.join(state, "images");
  const library = path.join(state, "themes");
  fs.mkdirSync(state, { recursive: true });
  const photos = path.join(home, "My Pictures");
  fs.mkdirSync(photos, { mode: 0o700 });
  fs.symlinkSync(photos, images);
  const initial = { schemaVersion: 1, themes: { unrelated: { transparency: 21 } } };
  fs.writeFileSync(preferences, serializeThemePreferences(initial));

  function rotate(filename, preset) {
    const image = path.join(images, filename);
    fs.copyFileSync(path.join(root, "presets", preset, "background.jpg"), image);
    execFileSync(path.join(root, "scripts/load-image-theme-macos.sh"),
      ["--from-library", filename, "--rotation", "--quiet", "--no-start"],
      { stdio: "pipe", env: { ...process.env, HOME: home, DREAMSKIN_LANG: "zh-CN" } });
    assert.deepEqual(fs.readdirSync(library), [id]);
    const expected = fs.readFileSync(image);
    for (const dir of [path.join(state, "theme"), path.join(library, id)]) {
      const theme = readJSON(path.join(dir, "theme.json"));
      assert.equal(theme.id, id);
      assert.equal(theme.name, "自动轮播");
      assert.ok(fs.readFileSync(path.join(dir, theme.image)).equals(expected));
    }
  }

  rotate("01.jpg", "preset-arina-hashimoto");
  const settings = readJSON(preferences);
  assert.deepEqual(settings.themes.unrelated, initial.themes.unrelated);
  assert.equal(settings.themes[id].transparency, 50);
  settings.themes[id] = {
    transparency: 67,
    surfaceTransparency: { sidebar: 40, composerFocused: 0 },
    appearanceOverrides: { overlayColor: "#112233", composerBlur: 15, imageZoom: 115 },
  };
  settings.appearanceProfiles = { [id]: { selected: "Custom", profiles: { Custom: settings.themes[id] } } };
  fs.writeFileSync(preferences, serializeThemePreferences(settings));
  const saved = path.join(library, id);
  const css = '[data-ds-part="root"] { color: var(--ds-theme-color-text); }\n';
  fs.writeFileSync(path.join(saved, "theme.css"), css);
  const config = readJSON(path.join(saved, "theme.json"));
  config.art.focusX = 0.35;
  fs.writeFileSync(path.join(saved, "theme.json"), JSON.stringify(config));
  rotate("02.jpg", "preset-gothic-void-crusade");
  assert.deepEqual(readJSON(preferences), settings);
  for (const dir of [saved, path.join(state, "theme")]) {
    assert.equal(fs.readFileSync(path.join(dir, "theme.css"), "utf8"), css);
    assert.deepEqual(readJSON(path.join(dir, "theme.json")), config);
  }
  fs.chmodSync(photos, 0o777);
  assert.throws(() => rotate("01.jpg", "preset-arina-hashimoto"), /must not be writable/);
  fs.chmodSync(photos, 0o700);
  const previous = fs.readFileSync(path.join(saved, "background.jpg"));
  fs.writeFileSync(path.join(saved, "theme.json"), JSON.stringify({ ...config, id: "unrelated" }));
  assert.throws(() => rotate("01.jpg", "preset-arina-hashimoto"), /belongs to another theme/);
  assert.deepEqual(fs.readFileSync(path.join(saved, "background.jpg")), previous);
  assert.deepEqual(fs.readFileSync(path.join(state, "theme", "background.jpg")), previous);
});
