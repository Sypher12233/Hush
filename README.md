# Hush

A macOS menu bar app for light-sensitive eyes, with a desktop card of quotes that change every few hours.

![Hush panel](docs/panel.png)

## Features

- **Light:** warmth, dimming below the normal minimum, softer whites, lower contrast, colour tints, greyscale
- **Scenes:** eight built in, plus your own, switched by hand, by time of day, by sunrise and sunset, or per app
- **Focus:** a reading strip, a spotlight, or dim everything except the active window
- **Monitor control:** real brightness, contrast and volume of external monitors, all matching your Mac's display or one at a time, with the brightness and volume keys
- **Mac controls:** Night Shift, dark mode, True Tone, keyboard backlight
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

- With more than one screen, choose under **Mac**: **Match all** (the default) makes every screen follow your Mac's own display. **One at a time** points the brightness keys at the screen you last clicked on, or the one with the app you switched to. That mode needs permission under Accessibility, and macOS asks again after an update.

**Update:** in the `hush` folder, run `git pull` and then `bash Install.command`. Your settings are kept.

**Uninstall:** run `bash Uninstall.command`. This also deletes your settings and logged hours.

## Tested screens

| Screen | Colour filter and quote card | Brightness, contrast, volume |
| --- | --- | --- |
| MacBook Air (Apple silicon) built-in, 1470×956 | Works | Set by macOS |
| External monitor, 2560×1440 | Works | New, not confirmed yet |

External control uses DDC/CI, which must be on in the monitor's own menu. It does not work through DisplayLink docks, on most TVs, on Intel Macs or on some built-in HDMI ports. Hush then dims the picture instead.

If Hush misbehaves on your screen, or alongside another app, please [let me know](#feedback). Reports that a screen works are just as useful. Run only one brightness app at a time, as MonitorControl, Lunar or BetterDisplay can fight with Hush over the same monitor.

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
| `ddc.h` | Messages to external monitors |
| `guard.sh` | Reopens Hush after a crash |
| `ui.html` | Settings panel |
| `card.html` | Quote card, generated from `tools/card.src.html` |
| `quotes.js` | The quotes and their looks |

Run the tests with `node tests/engine.test.js` and `cc tests/ddc_test.c -o /tmp/ddc_test && /tmp/ddc_test`.

## Privacy

Hush makes no network requests. Settings stay in `~/Library/Application Support/Hush/settings.json`, outside this repo.

## Notes

- Night Shift, True Tone, backlight, dark mode and greyscale use private macOS APIs, so Hush cannot go on the App Store and a macOS update may hide some controls.
- When Hush handles the brightness or volume keys, it checks each key press only to see if it is a brightness or volume key. Nothing is stored or sent.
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
