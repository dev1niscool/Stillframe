# Stillframe

Turn a photo or GIF into an image-only iPhone widget. Choose where it goes, pick a silhouette, then drag and pinch to frame the part you want to see. Imports and edits stay on your device.

![Photo crop examples for the Home Screen and Lock Screen](docs/widget-shapes.jpg)

| Placement | Photo styles |
| --- | --- |
| Home Screen · Small or Large | Fill the tile or crop the photo into a disc on a charcoal background. |
| Home Screen · Medium | Fill the row, round the ends into a pill, or narrow the photo into a strip. |
| Lock Screen · Circle | Fill the circle or inset a soft square. |
| Lock Screen · Rectangle | Fill the rectangle, round the ends into a pill, or use a thin horizontal strip. |

The strip height is adjustable on both screens. For a panoramic Lock Screen photo, start with **Lock Screen → Rectangle → Strip**, set the height, then position the subject. The photo uses the same two-slot placement as the rectangular widget.

## Install on your iPhone with Xcode

You’ll need an iPhone running iOS 17 or later, a Mac with Xcode 16 or later that supports your phone’s iOS version, and an Apple signing team that can provision App Groups. The app and its widget extension use a shared container for your media.

1. Download or clone the project and open `Stillframe.xcodeproj`.
2. Under **Xcode → Settings → Accounts**, sign in with your Apple account.
3. Open `Config/Signing.xcconfig`. Set `APP_ID` to a unique reverse-domain identifier such as `net.yourname.stillframe`. Set `DEVELOPMENT_TEAM` to your Apple team ID, or choose your team under **Signing & Capabilities** for both the **Stillframe** and **StillframeWidget** targets.
4. Check that both targets use automatic signing and the same App Group, such as `group.net.yourname.stillframe`. The project derives both bundle identifiers and the group from `APP_ID`. If signing reports an unavailable group, enable that group for both identifiers in your Apple Developer account and refresh the provisioning profiles.
5. Connect your unlocked iPhone to the Mac and trust the connection. Select the **Stillframe** scheme and your iPhone as the run destination. Choose **Product → Run**. Enable **Developer Mode** under **Settings → Privacy & Security** on the iPhone if prompted, then restart and confirm.

To export a signed IPA for a registered device, select a generic iOS device destination in Xcode, choose **Product → Archive**, then **Distribute App** in Organizer. Select a development/debugging or ad hoc distribution method for your team, include the registered iPhone, and export. Both the app and the embedded extension need profiles authorizing the same App Group.

## Make and place a widget

1. Open Stillframe and import a photo or GIF from Photos or Files. Choose **Medium** for the rectangle that spans a Home Screen row. For a Lock Screen crop, choose the circular or rectangular preview.
2. Drag to move the image, pinch or use the zoom slider to fill the preview, then give the composition a name. For GIFs, pause playback or scrub to the frame you want. Save.
3. Touch and hold an empty part of your Home Screen. Tap **Edit → Add Widget** (or **+** on iOS 17). Search for **Stillframe**, swipe to your size and tap **Add Widget**.
4. Touch and hold the widget, choose **Edit Widget**, then select your saved frame. For a GIF, leave **Loop GIF automatically** on. You can place the widget and leave it untouched.
5. To use tap previews or the slow slideshow instead, turn off automatic looping in that widget’s settings.

### Place one on the Lock Screen

Touch and hold the Lock Screen, tap **Customize → Lock Screen**, and tap the widget area below the clock. Choose **Stillframe**, then tap the circular or rectangular widget to add it. While still customizing, tap the placed widget to pick your saved composition. Tap **Done**.

Each silhouette shows only the photo. iOS controls the outer widget slot, Lock Screen tint, and any system label beneath Home Screen widgets. Colors on the Lock Screen depend on your wallpaper and system settings.

### Play a GIF

Open Stillframe once after upgrading so it can prepare GIFs already in your library. New imports are prepared when you save them. Choose **Edit Widget → Loop GIF automatically** on the placed widget. Stillframe fits one pass through the GIF into a two-second cycle. A GIF with up to 16 frames keeps every frame, including an 11-frame GIF. Longer GIFs use a selection from the full clip. The original GIF plays at its own speed in the app.

Automatic playback uses a bundled timer font to reveal images as the system clock advances. It needs a single widget timeline entry. iOS controls the clock cadence on each surface and may pause or skip frames. Reduce Motion and a dimmed Always-On display show the selected still. To use the tap-triggered excerpt or the slow slideshow, turn automatic looping off. [Fishtank timer-mask technique](https://github.com/winstondu/Fishtank) · [Apple’s dynamic-date documentation](https://developer.apple.com/documentation/widgetkit/displaying-dynamic-dates)

## Build an unsigned IPA

On a Mac with Xcode selected as the active developer directory, run this command from the project folder.

```sh
./scripts/unsigned-ipa.sh
```

The script writes `build/Stillframe-unsigned.ipa`. Each push to `main` also builds the app on GitHub. Open a successful [Build Stillframe run](https://github.com/dev1niscool/Stillframe/actions/workflows/ios.yml), download the **Stillframe-unsigned** artifact, and extract the IPA from the ZIP.

An unsigned IPA needs signing before iOS will install it. Use a signing setup that includes the embedded widget extension and preserves the matching App Group in both profiles. The Xcode installation above provisions both together.
