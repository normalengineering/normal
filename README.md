# Normal: Screen Time Control

**Unblock only what you need, for as long as you need it.**

Normal is a free, open-source Screen Time blocker for iPhone and iPad. Tap an NFC tag to unblock email for 15 minutes while social media and games stay blocked. Normal blocks email again when the timer ends.

[Download on the App Store](https://apps.apple.com/app/normal-screen-time-control/id6768861415) · [FAQ](https://www.normalengineering.org/#faq) · [Contributing](#contributing)

<p align="center">
  <img src="docs/screenshots/keys.png" width="32%" alt="Keys include an NFC tag on a desk, a QR code on a fridge, and two locations">
  <img src="docs/screenshots/groups.png" width="32%" alt="Separate Unblock buttons for social media, email, and entertainment apps">
  <img src="docs/screenshots/schedules.png" width="32%" alt="Schedules block distractions on weekdays and unblock email for half an hour each evening">
</p>

## Groups and timed unblocks

Choose apps, categories, and websites in **App Select**. Organize them into groups like Email, Social, and Entertainment. Block everything you selected with **Block All**, or block one group at a time.

Each group can have its own keys, default duration, and timer. Unblock YouTube for an hour to follow a workout and Messages for 15 minutes to reply to friends. When Normal blocks Messages again, your workout can continue.

## Keys

A key is something you scan or a place you go to unblock apps.

- Keep an **NFC tag** on your desk for work apps.
- Scan a **QR code** on the fridge to take a social media break.
- Use the **barcode** on your gym membership card to unblock your music app.
- Set the library as a **location** where you can unblock study apps.

A key from the **Keys** tab works for every group. A key you add directly to a group unblocks only that group.

## Schedules

Set recurring times to block or unblock apps and websites. For example, block social media on weekdays from 9 a.m. to 5 p.m. Add a second schedule to unblock it from noon to 12:30 p.m. You can check your feeds at lunch without scanning a key.

## Max Daily Limits

For extra protection, set a daily limit alongside your timed unblocks. A timer runs even when you put your phone down. A daily limit counts the time you spend using the apps across all your breaks.

Set a shared 30-minute limit for Instagram and TikTok. Spend 20 minutes on Instagram and you have 10 minutes left for either app. Once you reach the limit, both apps stay blocked until the daily reset. **Keys and schedules can't override a daily limit.**

You can also use **Max Daily Limits** in **Settings** without a key.

## More controls

- Start a timed unblock from a Home Screen widget and follow the countdown with a Live Activity.
- Block apps from Control Center or automate blocking with Shortcuts.
- Hide individually blocked apps from the Home Screen, App Library, and Search.
- Use **Block Adult Websites** to turn on Apple's built-in filter.

If you lose your key, **Emergency Unblock** in **Settings** clears all blocks and turns off your schedules. You get three uses. Each use returns after 180 days.

## Hide an app again when you leave it

1. In Normal, add a key, select the individual app in **App Select** and turn on **Hide Blocked Apps**. If you have several apps selected, create a group containing just this app.
2. While the app is visible, open **Shortcuts → Automation** and create an **App** automation. Choose the same app, select only **Is Closed** and choose **Run Immediately**.
3. Add Normal’s **Block Group** action and choose the single-app group. If the app is your only selection, you can use **Block All Apps** instead. Block All ends all active breaks.
4. Save the automation. Open the app and return to the Home Screen to test it. Use your normal key to unblock it again.

[Is Closed](https://support.apple.com/guide/shortcuts/setting-triggers-apde31e9638b/ios) also fires when you switch to another app. To stop automatic blocking, disable this automation in Shortcuts. The trigger depends on iOS and cannot guarantee that the icon disappears immediately.

## Privacy

Normal works offline. Your keys, groups, and schedules stay on your device. There are no accounts, analytics, or trackers. All features are free, with no subscription required.

## Contributing

Normal uses SwiftUI, SwiftData, and Apple's Screen Time APIs. It has no third-party dependencies.

Start with the [contributing guide](.github/CONTRIBUTING.md). Every pull request needs an issue. See the [build and test instructions](AGENTS.md#build-and-test), [blocking rules](docs/blocking-rules.md), and [design rules](docs/design-rules.md).

[MIT license](LICENSE)
