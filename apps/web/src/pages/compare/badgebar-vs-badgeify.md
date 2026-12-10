---
layout: ../../layouts/Post.astro
title: "BadgeBar vs Badgeify: unread badges in the Mac menu bar, compared"
description: BadgeBar and Badgeify both put your apps' unread counts in the Mac menu bar. Here's how their features, pricing and requirements compare, so you can pick the right one.
published: 2026-11-15
updated: 2026-11-15
---

BadgeBar and Badgeify solve the same problem. When you hide the Dock, you lose the red badges
that tell you how many unread messages each app has. Both apps read those badges and show them in
the menu bar instead. They differ in price, in how much you can customize, and in what else they
do.

This comparison was checked against **BadgeBar 0.4.0** and **Badgeify 1.15.0** (released October
15, 2026), using each app's own website, documentation and changelog. If something here is out of
date, please [open an issue](https://github.com/hk-vk/badgebar/issues).

**A note on bias:** this page is on BadgeBar's website, and was written by the people who make
BadgeBar. We've tried to be fair, and to say where Badgeify does more.

## The short version

- **Pick BadgeBar** if you want something free and open source, want to read the latest messages
  from the menu bar, want finer control over how badges look and animate, or want to use your
  counts in other tools.
- **Pick Badgeify** if you're on a Mac older than macOS 14, want the app in a language other than
  English, or want extras like subgroups, icon sizes or the Trash in your menu bar.

## Price

| | BadgeBar | Badgeify |
| -- | -- | -- |
| Price | Free | Free plan, Pro $9 a year, or Lifetime $19 |
| Free plan limits | None | Up to 3 apps, 1 group, default icons only, personal use |
| Macs per license | Any | 3 (Pro and Lifetime) |
| Source code | Open source (MIT) | Closed source |

Badgeify's website shows prices in your local currency. Its Free plan covers the basics; custom
icons and more than three apps need Pro or Lifetime. It offers a 7-day money-back guarantee.

## Requirements and install

| | BadgeBar | Badgeify |
| -- | -- | -- |
| macOS | 14 Sonoma or later | 11 Big Sur or later |
| Apple silicon and Intel | Yes | Yes |
| Homebrew | `brew install --cask hk-vk/tap/badgebar` | `brew install --cask badgeify` |
| Permissions | Accessibility; Full Disk Access is optional | Accessibility |
| Automatic updates | Yes | Yes |
| Languages | English | English, German, Japanese, Korean, Simplified and Traditional Chinese |

BadgeBar isn't notarized by Apple, so a copy downloaded from GitHub needs one extra click in
System Settings ▸ Privacy & Security the first time you open it. Installing with Homebrew skips
this.

## Features

| Feature | BadgeBar | Badgeify |
| -- | -- | -- |
| A menu bar icon per app, with its unread count | Yes | Yes |
| Badge styles | Count on the icon, number beside it, or a dot | Circle, text or dot |
| Badge colors | Yes | Yes, per app and group |
| Animate new unread items | Pulse, glow or shimmer, optionally repeating | Gentle pulse, blink or double blink |
| Groups with a combined count | Yes | Yes, with subgroups |
| Custom icons | App icon, monochrome, SF Symbols or your own image | App icon, recommended icons or your own SVG (paid) |
| Icon sizes | One size | Small, Normal or Large |
| Hide or dim icons with nothing new | Yes | Yes, and pin icons to always show |
| Hide icons for apps that aren't open | Yes | Yes, or make them transparent |
| Show apps you haven't added while they have a badge | Yes, optional | Not documented |
| Click to open the app | Yes, and click again to hide it | Yes |
| Read the latest messages from the menu bar | Yes, with Full Disk Access | No, it shows counts only |
| Mark an app's messages as read | Yes, in BadgeBar | Not documented |
| Quit an app from its icon | Yes | Not documented |
| Trash in the menu bar | No | Yes |
| Export and import settings | Yes | Yes, plus automatic backups |
| Use your counts in other tools | A JSON file, a change notification and `badgebar://` links | A command-line tool that prints JSON |

"Not documented" means we couldn't find the feature in Badgeify's documentation or changelog.
It doesn't always mean it's missing.

## Customization

Both apps let you change how icons and badges look. These are the options in BadgeBar's settings,
and what we could find for each in Badgeify:

| Option | BadgeBar | Badgeify |
| -- | -- | -- |
| Badge style per app and per group, or one default for all | Yes | Yes |
| What an icon does with nothing new: dim, hide or stay as is, per app and per group | Yes | Hide or make transparent, plus pinning |
| Separate colors for numbered badges and for badges without a number, like Slack's unread channels | Yes | One highlight color per app or group |
| Glow and shimmer effects, as well as a pulse | Yes | Pulse, blink and double blink |
| Keep animating every few seconds until you read it | Yes | Not documented |
| Effects switch to a gentle glow when Reduce Motion is on | Yes | Not documented |
| A searchable library of every SF Symbol on your Mac, for app and group icons | Yes | Not documented |
| A monochrome version of each app's icon | Yes | Not documented |
| Custom icons from any image you drop in | Yes, free | SVG files, on Pro or Lifetime |
| Choose how often badges refresh, from every half second to every 5 seconds | Yes | Not documented |
| How many past messages to keep per app, from 5 to 100 | Yes | No, it doesn't keep messages |
| Show or hide message text in previews | Yes | No, it doesn't show messages |
| Turn off click-again-to-hide | Yes | Not documented |
| Hide the app's own menu bar icon | Yes | Not documented |
| Light, dark or automatic app icon | Yes | Not documented |
| Icon size | One size | Small, Normal or Large |
| Subgroups inside a group | No | Yes |

Every BadgeBar option above is free. On Badgeify's free plan, custom icons and more than three
apps aren't available.

## How each one reads your badges

Both apps work the same way underneath. macOS draws badges on Dock icons, and both read them
through the Accessibility API. That has two consequences for both apps:

- An app has to be running to have a badge. Both apps can still show its icon while it's closed.
- If an app turns off its own Dock badge, neither one can see a count. Check **Badge application
  icon** in System Settings ▸ Notifications, and the app's own settings.

BadgeBar can also read the notifications macOS has saved on your Mac, if you allow Full Disk
Access, which is how it shows message previews when you right-click an icon. Badgeify doesn't
read notification content. Both say your data stays on your Mac.

## Working with menu bar managers

Both apps work alongside Bartender, Ice, Thaw and Hidden Bar. Badgeify's documentation notes
that Hidden Bar can move newly added icons into its hidden section, and has notes on Ice; the same
behavior can affect any app whose icons come and go. See
[free Bartender alternatives](/blog/free-bartender-alternatives/) for a comparison of the
managers themselves.

## Sources

- [Badgeify pricing](https://badgeify.app/pricing/)
- [Badgeify changelog](https://badgeify.app/changelog/)
- [Badgeify documentation](https://docs.badgeify.app/)
- [BadgeBar README](https://github.com/hk-vk/badgebar#readme) and
  [changelog](https://github.com/hk-vk/badgebar/blob/main/CHANGELOG.md)
