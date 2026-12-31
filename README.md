# desk widgets

I wanna be more productive, so I made some widgets that sit on my Mac desktop and keep me honest.

<img src="screenshot.png" width="480" alt="The clock and widgets">

- **clock**: the little moon goes around once a minute
- **applied**: internships I applied to today. Click to add one.
- **contributions**: my GitHub contributions today
- **study**: click it when I've studied
- **time left**: one window per hour until midnight, then it tells me to go to bed

Everything resets at 4 AM because I stay up late, except contributions, which follow GitHub and reset at midnight.

## Run it

You need a Mac with Xcode Command Line Tools. Sign in to the `gh` CLI so it can see your contributions.

```
./build.sh
open ~/Applications/"Desk Widgets.app"
```

Want it there every time you log in? Add it to Login Items in System Settings.

The look is in `widgets.html`, everything else is in `main.swift`. I made it to match my wallpaper, so it looks best on a light one. My screen is 1440 x 900 and it scales from there.
