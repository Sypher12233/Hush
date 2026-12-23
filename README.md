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
- **Widget friendly:** the card sizes itself to each screen and moves off your desktop widgets. Hold ⌥ Option as you let go to leave it on one

![Quote cards](docs/quote-cards.jpg)

## Install

You need macOS 12 or later. Hush is made and used on macOS 27 with Apple silicon. Other versions and Intel Macs should work but are untested, so please [tell me](#feedback) how it goes.

1. Open **Terminal** and install Apple's free Command Line Tools. Skip this if you already have them.
   ```
   xcode-select --install
   ```
2. Download Hush and build it on your Mac:
   ```
   git clone https://github.com/Sypher12233/hush.git
   cd hush
   bash Install.command
   ```

Hush opens by itself and sits in your menu bar as a hazy sun. The app goes in the `Applications` folder inside your home folder.

**Without git:** choose **Code > Download ZIP** on this page, unzip it, then run `bash ~/Downloads/hush-main/Install.command`. Use Terminal for this, because macOS blocks downloaded scripts that you double-click.

**Good first steps**
- Click the menu bar icon and pick a scene. If the screen ever gets too dark, press ⌃⌥⌘O.
- To follow sunrise and sunset, turn it on under **Auto** and enter your latitude and longitude. The default is Greenwich, London.
- To start Hush with your Mac, turn on **Open Hush at login** under **Mac** (macOS 13 or later).

**Update:** in the `hush` folder, run `git pull` and then `bash Install.command`. Your settings are kept.

**Uninstall:** run `bash Uninstall.command`. This also deletes your settings and logged hours.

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

## Feedback

I would love to hear what works, what doesn't and what you would like added.

- **Bugs, ideas and quotes:** [open a request here](https://github.com/Sypher12233/hush/issues/new/choose)
- **Anything else:** message me on [LinkedIn](https://www.linkedin.com/in/uzair-khan-2655a2386/)

Pull requests are welcome too.

## Licence

The code is under the [MIT licence](LICENSE), so you can use, change and share it. The fonts inside `card.html` keep their own licences, listed in [`licenses/FONTS.txt`](licenses/FONTS.txt). Quotes belong to their authors.

## Author

Made by **Uzair Khan**, a Computer Networks Engineering student. Connect with me on [LinkedIn](https://www.linkedin.com/in/uzair-khan-2655a2386/).

Built with the help of [Claude](https://claude.ai), Anthropic's AI assistant.
