# Changelog

## 1.3.0 (6)

- The run screen shows current speed, average speed, top speed, last lap and average lap. They hold for 5 s so they can be read, and a new lap shows at once.
- Finish is projected from your last four laps (all of them, under four).
- Laps moved to the bottom. Tap them for the graph and every lap, redrawn every 5 s while you run.
- Advanced → units: mph and miles, or km/h and kilometres, everywhere.
- Lap 1 is timed from when you joined the track, not from Start.
- The track is drawn as the average of your completed laps (a median, outlier fixes and laps left out), redrawn after every lap. During lap 1 it is a faint first guess, redrawn every 5 s. The note under the numbers says which: "first lap, sensing" or "average of N laps".
- Any shape and size of loop is a track, a round school track or a mile-long loop. A standard 400 m track is used only when your laps fit one; Advanced and the profile show your track's measured lap, and goals in laps use it.
- A lap on a sensed track no longer reads short for fast runners (the path averaged 5 fixes, which cut the bends: 2% short at 14 mph, so speed and distance read 2% low). It now averages 2.
- The way round is known within the first bend.
- GPS gone for 8 s or more: you are taken to have stayed on the track, laps and distance come from the time away, and nothing is drawn across the infield.
- Stepping into the infield is not off the track. Off the track and back: laps count again from your next pass.
- Advanced → direction up: the track turns so the way you run points up (off by default).
- History: tap or drag along the speed graph for a lap's time, speed and peak. The run page ends with the track and what a lap of it is: metres, laps a mile (or km), laps a half marathon.
- Lap 1 is compared every 5 s with five common track shapes (standard 400 m, two-radius bends, square ends, 440 yards, 200 m indoor). The closest is drawn faint, and once you have run half a lap's worth of bend it becomes your track, moved toward your own fixes. From lap 2 on, the average of your laps.
- A fix much worse than the phone's usual (over 12 m and 1.6× its median) is left out, and you are taken along the track between good ones.
- The app closed mid-run (swiped away, or stopped by Android) and opened again: the laps run while it was closed count, up to 10 minutes away.

## 1.2.2 (5)

- Remove the manual clockwise/counter-clockwise switch. Track direction is detected automatically.
- Add Developer at the bottom of Advanced with the installed app version and run export.
- Export past routes and lap splits, and capture GPS fixes for replay on new runs.
- Share a single run as a JSON attachment with the system share sheet.
- Use the black brush-track icon with the red dot on Android and iPhone.

## Android 1.2.0 (3), patch 3

- Every speed cap is the world record run 20% faster: 12.53 m/s for any moment (100 m in 9.58 s), 11.16 m/s for a lap (400 m in 43.03 s), so a 400 m lap counts down to 35.9 s.
- A redrawn track no longer wipes the lap in progress when the first fix sat a little off it (rough GPS lost a lap in about 1 run in 25).

## Android 1.2.0 (3), patch 2

- A jump in GPS position (a stale first fix, or a GPS simulator) is no longer counted as running: no laps or impossible speeds from it, and a run that has not moved yet starts where GPS settled.
- No lap is ever counted quicker than a world record.

## 1.2.1 (4) - iOS TestFlight

- Explain why location is needed during a run, including when the screen is locked.
- Remove the unused Always permission request from the iOS release build.
- Add Settings → About with links to the source code and Dreamers Inc.
