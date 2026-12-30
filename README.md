# Normal

Normal is an open-source Screen Time blocker for iPhone and iPad. Use an NFC tag, QR code, barcode, or location as a key to unblock apps and websites. All features are free, with no subscription required.

[Download on the App Store](https://apps.apple.com/app/normal-screen-time-control/id6768861415) · [FAQ](https://www.normalengineering.org/#faq) · [Contributing](#contributing)

<p align="center">
  <img src="docs/screenshots/keys.png" width="32%" alt="Keys include an NFC tag on a desk, a QR code on a fridge, and two locations">
  <img src="docs/screenshots/groups.png" width="32%" alt="Separate Unblock buttons for social media, email, and entertainment apps">
  <img src="docs/screenshots/schedules.png" width="32%" alt="Schedules block distractions on weekdays and unblock email for half an hour each evening">
</p>

## Use a book as your key

Leave a book in the kitchen. To check social media in bed, you'll have to get up and scan its barcode.

1. Give Normal access to Screen Time. In **App Select**, choose your social media apps and websites.
2. In **Keys**, tap **Add Key**. Name the key and choose **QR / Barcode**. Scan the book's barcode and save the key.
3. On **Home**, tap **Block All**. Choose **Block without key** and confirm.
4. For a break, tap **Unblock All** and choose **QR Code / Barcode**. Scan the book again. Select 15 minutes and tap **Confirm**.

Normal blocks the apps and websites again when the timer ends.

## More ways to use Normal

- Put email and social media in separate **Groups** so you can check your inbox while your feeds stay blocked.
- Use **Schedules** to block games on weekdays from 9 a.m. to 5 p.m. Add an unblock schedule for your lunch break.
- In **Settings**, open **Max Daily Limits** to give Instagram and TikTok a shared 30 minutes a day. Daily limits work without a key. Once you reach a limit, scanning a key won't extend it.
- Turn on **Hide Blocked Apps**. Apps you block individually disappear from the Home Screen, App Library, and Search.
- Use **Block Adult Websites** to turn on Apple's built-in filter.

If you lose your key, **Emergency Unblock** in **Settings** clears all blocks and turns off your schedules. You get three uses. Each use returns after 180 days.

## Privacy

Normal works offline. Your keys, groups, and schedules stay on your device. There are no accounts, analytics, or trackers.

## Contributing

Normal uses SwiftUI, SwiftData, and Apple's Screen Time APIs. It has no third-party dependencies.

Start with the [contributing guide](.github/CONTRIBUTING.md). Every pull request needs an issue. See the [build and test instructions](AGENTS.md#build-and-test), [blocking rules](docs/blocking-rules.md), and [design rules](docs/design-rules.md).

[MIT license](LICENSE)
