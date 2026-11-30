# Troubleshooting

Start with **copy diagnostics** in the menu bar, or read `~/Library/Logs/kyber/kyber.log`.

## A speaker is silent or very quiet

Each output has its own volume in macOS, applied after kyber.'s slider. The volume keys only reach the
Mac's default output, so a second speaker can sit at a few percent without you knowing. kyber. raises a
speaker below 25% (or muted) to 50% when you press play. If you lower it afterwards, its strip shows
"speaker at N%" with a **raise** button. You can also set it in Audio MIDI Setup.

## Nothing plays and the permission banner shows

macOS is blocking System Audio Recording. Choose **open settings**, allow kyber. under
Privacy & Security › Screen & System Audio Recording, then press play again.

Ad-hoc builds get a new code signature every rebuild, so macOS asks again each time. Build with
`KYBER_SIGN_IDENTITY="Apple Development: …"` to keep the grant.

## Audio is heard from the Mac too

kyber. mutes the tapped audio while it plays. If you hear it twice, kyber. probably isn't routing:
check the status says playing, and that neither speaker is the Mac's own output by mistake.

## Echo between the speakers

Bluetooth devices have different built-in delays. Press **sync**: **mic** for speakers, **tap** for
anything else (hearing aids, earbuds) or when the mic can't hear a speaker. To fine-tune by ear, press
**test** and raise **delay** on the device that clicks first.

Tap sync tips: tap as soon as you hear each click, don't try to predict it, and make sure you can hear
only the device being measured (its color and name are on the tap pad). "taps were uneven" means the
taps were scattered; try again in a quieter spot.

## Delays changed when I picked a device

If every chosen device has a saved lag from an earlier sync, kyber. fills in the delays from those lags
("saved · tap" or "saved · mic" on each strip). Bluetooth lag can shift a little between connections;
if you hear an echo, sync again. To stop using a device's saved lag, choose "forget saved lag" in its
picker.

## Mic sync can't hear a device

The Mac's microphone only hears sound in the room. Hearing aids, implant processors and earbuds play
into the ear, so use tap sync for them. For a speaker, turn it up, point it at the Mac and keep the room
quiet. If the microphone was denied, allow kyber. in Privacy & Security › Microphone.

## "check timing" after a device comes back

Bluetooth latency can shift after a reconnect, so a synced delay may no longer fit. Sync again, or check
by ear with **test**.

## Brief dropouts

The log lines `Buffer underrun — base latency raised to N ms` mean the engine added buffering after a
glitch. A few at the start are normal. Many in a row usually mean radio congestion: move to 5 GHz Wi-Fi
or bring the speakers closer.

## "audio clock jumped" in the log

Common with AirPods and other earbuds that renegotiate their link. The engine re-locks to the timeline.
If a jump is followed by an audible echo, re-check timing.
