# Hush

A macOS menu bar app for light-sensitive eyes, with a desktop card of quotes that change every few hours.

![Hush panel](docs/panel.png)

## Features

- **Light:** warmth, dimming below the normal minimum, softer whites, lower contrast, colour tints, greyscale
- **Scenes:** eight built in, plus your own, switched by hand, by time of day, by sunrise and sunset, or per app
- **Focus:** a reading strip, a spotlight, or dim everything except the active window
- **Mac controls:** brightness, Night Shift, dark mode, True Tone, keyboard backlight
- **Eye breaks** and a gentle brighten after sleep
- **Quote card:** 24 quotes, each with its own font and background, and a 10,000-hour tracker

![Quote cards](docs/quote-cards.jpg)

## Install

Needs macOS 12 or later and Apple's Command Line Tools (`xcode-select --install`).

```
bash Install.command
```

This builds the app on your Mac and puts it in `~/Applications`. `Uninstall.command` removes it.

## Shortcuts

Hold ⌃⌥⌘ and press:

| Key | Action |
| --- | --- |
| R | Relief scene |
| O | Filter on or off |
| ↓ ↑ | Dimmer, brighter |
| ← → | Cooler, warmer |
| F | Next focus mode |
| B | Rest my eyes |
| N | Next quote |
| H | Open Hush |

## How it works

| File | Role |
| --- | --- |
| `engine.js` | All decisions: scenes, fades, schedule, rules, hours |
| `main.m` | Native shell that carries them out |
| `ui.html` | Settings panel |
| `card.html` | Quote card, generated from `tools/card.src.html` |
| `quotes.js` | The quotes and their looks |

Run the tests with `node tests/engine.test.js`.

## Privacy

Hush makes no network requests. Settings stay in `~/Library/Application Support/Hush/settings.json`, outside this repo.

## Notes

- Night Shift, True Tone, backlight, dark mode and greyscale use private macOS APIs, so Hush cannot go on the App Store and a macOS update may hide some controls.
- Hush is not a medical device.
- Embedded fonts keep their own licences: see `licenses/FONTS.txt`. Quotes belong to their authors.

## Author

Made by **Uzair Khan**, a Computer Networks Engineering student. Connect with me on [LinkedIn](https://www.linkedin.com/in/uzair-khan-2655a2386/).

Built with the help of [Claude](https://claude.ai), Anthropic's AI assistant.
