# desk widgets

I wanna be more productive, so I made some widgets that sit on my Mac desktop and keep me honest.

<img src="screenshot.png" width="480" alt="The clock and widgets">

- **clock**: the little moon goes around once a minute
- **applied**: internships I applied to today. Click to add one.
- **contributions**: my GitHub contributions today
- **study**: click it when I've studied
- **time left**: one window per hour until midnight, then it tells me to go to bed

Everything resets at 4 AM because I stay up late, except contributions, which follow GitHub and reset at midnight.

## The notch

My Mac doesn't have a notch, so I made one. Hover over the top middle of the screen to open it. In full screen it stays hidden until you push the mouse to the top.

- **music**: what's playing, with the YouTube thumbnail. Drag the bottom edge to skip around
- **apply**: reads the job from my Chrome tab so I can log it. It checks that the page is really an internship first. It also copies my links and the prompt I use to find internships, and opens my tracker
- **focus**: a study timer that checks off study when it's done. Drag the bottom edge to set how long

The + for applications and the button that keeps my Mac awake are on every tab.

Control + Option + A logs an application from anywhere.

## Run it

You need a Mac with Xcode Command Line Tools. Sign in to the `gh` CLI so it can see your contributions.

```
./build.sh
open ~/Applications/"Desk Widgets.app"
```

The first time you open the apply tab, your Mac asks if it can control Chrome. That is to read the job you have open and find the YouTube tab that's playing.

Want it there every time you log in? Add it to Login Items in System Settings.

The widgets are in `widgets.html` and `main.swift`, the notch is in `notch.html`, `notch.swift`, `look.swift`, `jobs.swift` and `media.js`. I made it to match my wallpaper, so it looks best on a light one. My screen is 1440 x 900 and it scales from there.
