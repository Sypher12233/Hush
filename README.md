# Hush

A macOS menu bar app for light-sensitive eyes, with a desktop card of quotes that change through the day.

**Mac only at the moment.** There is no version for Windows, Linux, iPhone or iPad.

![Hush panel](docs/panel.png)

## Features

- **Light:** warmth, dimming below the normal minimum, softer whites, lower contrast, colour tints, greyscale
- **Scenes:** eight built in, plus your own, switched by hand, by time of day, by sunrise and sunset, or per app
- **Focus:** a reading strip, a spotlight, or dim everything except the active window. The focus can match your scene, show at normal brightness, or be extra bright while the rest stays dim
- **Monitor control:** real brightness, contrast and volume of external monitors, all matching your Mac's display or one at a time, with the brightness and volume keys
- **Mac controls:** Night Shift, dark mode, True Tone, keyboard backlight
- **Eye breaks** and a gentle brighten after sleep
- **Quote card:** 24 quotes, each with its own font and background, and a 10,000-hour tracker
- **Widget friendly:** the card sizes itself to each screen and moves off your desktop widgets. Hold ⌥ Option as you let go to leave it on one

![Quote cards](docs/quote-cards.jpg)

## Install

You need a Mac with macOS 12 or later. Hush is made and used on macOS 27 with Apple silicon. Other versions and Intel Macs should work but are untested, so please [tell me](#feedback) how it goes.

| | Do this |
| --- | --- |
| **You are new to Hush** | [Install it for the first time](#first-time) |
| **You already have Hush** | [Update it](#update) |

Both end with the same command, `bash Install.command`. The difference is the step before it: the first time you **download** Hush, and after that you **fetch the newest version** into the folder you already have.

### First time

1. Open **Terminal** and install Apple's free Command Line Tools. Skip this if you already have them.
   ```
   xcode-select --install
   ```
2. Download Hush and build it on your Mac:
   ```
   cd ~
   git clone https://github.com/Sypher12233/hush.git
   cd hush
   bash Install.command
   ```

Keep the `hush` folder, because you need it to update. It is in your home folder.

Hush opens with a short welcome page. Your screen stays as it is until you pick a look or press **Start**. It asks for no permissions. After that, it sits in your menu bar as a hazy sun. The app goes in the `Applications` folder inside your home folder.

### Update

Open **Terminal** and run:
```
cd ~/hush
git pull
bash Install.command
```

- You don't need to quit Hush first. It closes, updates and opens again by itself.
- Your settings and logged hours are kept.
- See [what changed](#updates) in each version.
- If you put the `hush` folder somewhere else, use its place instead of `~/hush`.
- If you allowed Hush to use the brightness keys, macOS may ask you to [allow it again](#turn-on-one-at-a-time).

### Without git

This works for both installing and updating. Choose **Code > Download ZIP** on this page, unzip it, then run `bash ~/Downloads/hush-main/Install.command`. To update, delete the old `hush-main` folder and ZIP first, then do the same again. Use Terminal for this, because macOS blocks downloaded scripts that you double-click.

### After installing

- Click the menu bar icon and pick a scene. If the screen ever gets too dark, press ⌃⌥⌘O.
- To follow sunrise and sunset, turn it on under **Auto** and enter your latitude and longitude. The default is Greenwich, London.
- To start Hush with your Mac, turn on **Open Hush at login** under **Mac** (macOS 13 or later).
- With more than one screen, see [brightness on several screens](#brightness-on-several-screens).

**Uninstall:** in the `hush` folder, run `bash Uninstall.command`. This also deletes your settings and logged hours.

## Focus: keep one part of the screen bright

Focus darkens everything except the part you are using. Open the **Focus** tab, or press ⌃⌥⌘F to step through the modes.

<img src="docs/focus.png" width="380" alt="The Focus tab: Spotlight is on, with Normal chosen under Brightness in the focus">

**1. Pick what stays clear.**

- **Ruler:** a strip that follows the pointer, for reading line by line
- **Spotlight:** a soft circle that follows the pointer
- **Window:** the window you are using. The Dock and the apps at the side in Stage Manager light up while you point at them. Click the desktop to light up your widgets, a little softer

Notifications stay bright in all three. When you open Mission Control or App Exposé (all windows of one app), the dark goes away so you can see every window and choose.

**2. Set the surroundings.** **Darkness around it** sets how dim they get. **Size** changes the strip or circle.

**3. Choose the brightness in the focus.**

| Choice | What you see in the focus |
| --- | --- |
| **Same as scene** (the default) | The scene you picked, including its dimming |
| **Normal** | No dimming or softened whites. Warmth, tint and contrast stay |
| **Extra** | Like Normal, with dark and middle tones lifted too. Helps with dark pages and dim photos |

For example, pick the **Relief** scene, then **Spotlight** and **Normal**. The circle is bright and the rest of the screen stays dim.

- **Normal** looks the same as **Same as scene** when your scene has no dimming or softened whites, such as **Clear**.
- **Extra** does not go above the brightness your screen is set to, so white looks the same as in **Normal**. It needs the **Precise** method, which is the default.

### If it gets too dark

- **Move the pointer to the menu bar.** The screen lightens while the pointer is there, so you can find the Hush icon.
- **Press ⌃⌥⌘O.** The filter and the focus both turn off. Press it again to bring them back.
- **Hold ⌃⌥⌘ and scroll up** to lighten the surroundings, or down to darken them.

## Brightness on several screens

Choose how it works under **Mac > Screen brightness**:

- **Match all** (the default): every screen follows your Mac's own display. It needs no permission while your Mac's own display is on.
- **One at a time:** the brightness keys control the screen you last clicked on, or the one with the app you switched to. This needs a permission, set up below.
- **Off:** each screen keeps its own level, and the keys work as macOS sets them. The sliders still work.

### Turn on One at a time

> **Know what you are allowing.** macOS gives this as one very broad permission, which covers your files, messages, photos and everything you type. Hush uses it only to catch the brightness and volume keys. It stores no key presses and makes no network requests, and you can check that in [`main.m`](main.m). If you are not comfortable with it, stay on **Match all**.

These steps are for macOS 27.

**1. In Hush, open the Mac tab.** Choose **One at a time** (1), then press **Allow Hush to use the keys** (2). System Settings opens.

<img src="docs/keys-1.png" width="460" alt="Hush, Mac tab: One at a time, then the Allow Hush to use the keys button">

**2. Press + (1) and choose Hush (2).** If Hush is not in the list, press **Choose App** and pick it from the `Applications` folder inside your home folder.

<img src="docs/keys-2.png" width="560" alt="System and App Protection Override in System Settings: the plus button, then Hush">

**3. Press Override System Protections.** The other choice, **Choose Apps**, has not been tested with Hush.

<img src="docs/keys-3.png" width="560" alt="The Override System Protections button at the bottom left">

**4. Read each item and press OK beside all five (1).** Then press **Allow System & App Protection Override** (2).

<img src="docs/keys-4.png" width="460" alt="Five OK buttons, then Allow System and App Protection Override at the bottom left">

**5. Go back to Hush.** Within about 10 seconds the **Allow** button disappears, and the keys work on the screen you click.

- **After an update:** macOS asks again when Hush has changed, so repeat these steps.
- **To take the permission back:** select Hush in the same list and press **−**.
- **On older macOS versions:** turn on Hush in **System Settings > Privacy & Security > Accessibility** instead.

## Tested screens

| Screen | Colour filter and quote card | Brightness |
| --- | --- | --- |
| MacBook Air (Apple silicon) built-in, 1470×956 | Works | Set by macOS |
| External monitor, 2560×1440 | Works | Works |

Contrast and volume on external monitors are new and not confirmed yet. External control uses DDC/CI, which must be on in the monitor's own menu. It does not work through DisplayLink docks, on most TVs, on Intel Macs or on some built-in HDMI ports. Hush then dims the picture instead.

If Hush misbehaves on your screen, or alongside another app, please [let me know](#feedback). Reports that a screen works are just as useful. Run only one brightness app at a time, as MonitorControl, Lunar or BetterDisplay can fight with Hush over the same monitor.

## Shortcuts

Hold ⌃⌥⌘ and press:

| Key | Action |
| --- | --- |
| R | Relief scene |
| O | Filter and focus on or off |
| ↓ ↑ | Dimmer, brighter |
| ← → | Cooler, warmer |
| F | Next focus mode |
| Scroll | Lighter or darker around the focus |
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

## Permissions

**Hush needs no permissions by default.** One optional permission lets it handle the brightness and volume keys.

| Feature | Permission |
| --- | --- |
| Warmth, dimming, scenes, tints, focus modes, eye breaks | None |
| Quote card and hours tracker | None |
| **Match all**, while your Mac's own display is on | None |
| Brightness, contrast and volume sliders for monitors | None |
| Night Shift, dark mode and the ⌃⌥⌘ shortcuts | None |
| **One at a time** | System & App Protection Override |
| **Volume keys work on monitor speakers** | System & App Protection Override |
| Brightness keys in **Match all** with the MacBook lid closed | System & App Protection Override |

On older macOS versions this permission is called **Accessibility**. [How to turn it on, and off again](#turn-on-one-at-a-time).

**Why it is so broad:** Hush has to catch a brightness key before macOS acts on it, and macOS puts that in the same group as reading your files, photos and typing. Hush does not use the rest.

**What Hush can see without any permission:** where you click, scrolling while a focus mode is on, which app is in front, and the position and size of open windows and the Dock. It uses this to keep off your widgets and pick the right screen. It does not read window titles or contents.

## Privacy

Hush makes no network requests. Settings stay in `~/Library/Application Support/Hush/settings.json`, outside this repo.

## Notes

- Night Shift, True Tone, backlight, dark mode and greyscale use private macOS APIs, so Hush cannot go on the App Store and a macOS update may hide some controls.
- When Hush handles the brightness or volume keys, it checks each key press only to see if it is a brightness or volume key. Nothing is stored or sent.
- Hush is not a medical device.

## Updates

Newest first. To get the latest version, follow [Update](#update).

### 1.9.1 (26 December 2026)

| Issue | What changed |
| --- | --- |
| In **Window** focus, a save or open window went dark after you switched to another app and back | It stays lit, together with the window it belongs to, in every app |

### 1.9 (25 December 2026)

| Issue | What changed |
| --- | --- |
| In **Spotlight** and **Ruler** focus, notifications were as dark as the rest of the screen | They stay bright in every focus mode, on every screen |
| In Mission Control and App Exposé, only the active window was bright, so the others were hard to choose from | The dark goes away while you choose, then comes back around the window you picked |
| In **Window** focus, a window went dark when it opened a list or dialog of its own, such as a browser's search suggestions | The window stays lit, and so does what it opened |

### 1.8 (25 December 2026)

| Issue | What changed |
| --- | --- |
| In **Window** focus, widgets stayed too dark to read after a click on the desktop | They light up, softer than the active window, until you use another window or app |

### 1.7.2 (25 December 2026)

| Issue | What changed |
| --- | --- |
| In **Window** focus with Stage Manager, clicking the desktop lit up a small Finder preview at the side | A preview no longer counts as the active window |

### 1.7.1 (25 December 2026)

| Issue | What changed |
| --- | --- |
| With two screens in **Window** focus, Spotlight could be half dark on the external one | Each screen is handled by itself, and Spotlight stays fully lit |

### 1.7 (25 December 2026)

| Issue | What changed |
| --- | --- |
| In **Window** focus, the Dock and the apps beside the screen in Stage Manager stayed dark, so it was hard to pick one | Each lights up while you point at it |

### 1.6 (25 December 2026)

| Issue | What changed |
| --- | --- |
| The focus was as dim as the rest of the scene | **Brightness in the focus** can be the same as the scene, normal or extra bright while the surroundings stay dim |
| On a very dark screen it was hard to find Hush, and ⌃⌥⌘O left the focus darkness on | The screen lightens when the pointer is at the menu bar, ⌃⌥⌘O also turns off the focus, and ⌃⌥⌘ with scrolling changes the darkness |
| In **Window** focus, the darkness lagged behind a window you dragged | The dark layer now sits right behind the window, so it keeps up |
| It was unclear whether to install or update | Separate steps for each in this README, and the installer says which one it is doing |

### 1.5 (23 December 2026)

| Issue | What changed |
| --- | --- |
| Hush changed the screen as soon as it was first opened | A welcome page lets you choose first, and nothing changes until you do |
| Every screen had to be matched or controlled by the keys | **Off** lets each screen keep its own level |
| Quotes changed only every four hours | They change every hour by default |

### 1.4 and 1.4.1 (23 December 2026)

| Issue | What changed |
| --- | --- |
| Screens could end up at different brightness levels | **Match all** makes every screen follow your Mac's display, or **One at a time** controls the one you are using |
| Hush's brightness display looked different from the macOS one | It now has the same shape and place |

### 1.3 (23 December 2026)

| Issue | What changed |
| --- | --- |
| Hush could not change the real brightness of external monitors | Brightness, contrast and volume controls for monitors that support them |
| Hush could be hard to reach with a full menu bar, or stay closed after a crash | It can show in the Dock, and it reopens after a crash |

### 1.1 to 1.1.3 (23 December 2026)

| Issue | What changed |
| --- | --- |
| The quote card could cover desktop widgets, or not suit the screen's size | It sizes itself to each screen and moves off widgets. Hold ⌥ Option as you let go to leave it on one |
| The card could move away from where you dropped it, even with no widget there | It stays where you drop it unless a widget is in the way, and it reacts as soon as you let go |

### 1.0 (23 December 2026)

The first version: scenes, warmth and dimming, focus modes, eye breaks and the quote card.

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
