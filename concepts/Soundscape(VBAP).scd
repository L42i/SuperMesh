// Soundscape for the speaker array, with Kuiper doing the spatialization.
// Same scene as "Soundscape (draft 2).scd". The difference: instead of mixing everything to
// stereo, each sound gets its own output channel, and SuperCollider tells Kuiper where in the
// room that channel should come from. Kuiper turns that into the 13 speakers (VBAP).
//
//   cameras -> master_enhanced.py -> this script -> one channel per sound -> Kuiper -> speakers
//                                         \-- /source/aed (where each sound is) --> Kuiper :6666
//
// Before running:
//   1. Start Kuiper first, with a config whose "inputDevice" is "SuperCollider" (config/couch-204.json)
//   2. Then run this whole block. It restarts the server once so it has enough output channels.
//
// Calibrating the room (once per camera setup, saved to soundscape-calibration.txt next to this file):
//   stand on the sweet spot (middle of the speakers) and run   ~mark.value(\center)
//   stand ~1.5 m toward the front (between speakers 1 and 2)   ~mark.value(\front)
//   stand ~1.5 m to the left of the sweet spot                 ~mark.value(\left)
// Until then the tracking axes are used as-is, so directions may be rotated or mirrored.

(
s = Server.default;
~here = thisProcess.nowExecutingPath !? { |p| p.dirname };
// the folder this file is in (only known right now, not later inside the Routine)

// Channel layout: which output channel (= Kuiper source number) each sound uses
~ch = (
    waterfall: 0, drips: 1, leaves: 2, rain: 3, thunder: 4, waves: 5,
    wind: 6,      // 2 channels: 6 and 7
    birds: 8,     // 3 channels: 8, 9 and 10
    mist: 11      // 4 channels: 11 to 14
);
~numOuts = 16;   // Kuiper source 0 = SuperCollider out_1, and so on

s.options.numOutputBusChannels = ~numOuts;
s.options.numInputBusChannels = 0;
// Connect our outputs straight to Kuiper's inputs, instead of to the speakers directly
"SC_JACK_DEFAULT_OUTPUTS".setenv("kuiper");

Routine({

    // The server needs a restart to pick up the new number of outputs (only the first time)
    if(s.serverRunning and: { ~bootedOuts != ~numOuts }, {
        s.quit;
        3.wait;
    });
    s.bootSync;
    ~bootedOuts = ~numOuts;

    // Settings
    ~soundFolder = ~here !? { |dir| dir +/+ "sounds/" }
        ?? { "/Users/sunidhitumuluru/Downloads/Sounds/" };
    // the sounds folder next to this file (keep the slash at the end)

    ~flipX = 1;   // set to -1 if left/right feels mirrored
    ~flipZ = 1;   // set to -1 if top/bottom feels swapped

    ~moveMin = 0.1;     // how fast you must move before leaves start
    ~moveRange = 0.6;   // how much faster until leaves are at full volume

    ~buffer = 0.15;       // how far past a square's edge you must go before its sound switches off
    ~thunderGap = 3;      // minimum seconds between lightning strikes
    ~cellOn = ();         // remembers which squares you're currently "in"
    ~lastThunder = -100;  // time of the last lightning strike

    ~vol = (            // volume of each sound, 0 to 1
        birds: 0.6, leaves: 0.5, rain: 0.5, drips: 0.5, waterfall: 0.7,
        waves: 0.6, wind: 0.7, thunder: 0.8, mist: 0.3
    );

    if(~loop.notNil, { ~loop.stop });
    // if you re-run the script, stop the old update loop first


    // Kuiper
    ~kuiper = NetAddr("127.0.0.1", 6666);   // Kuiper's OSC port

    // Where each sound lives, in tracking coordinates (same numbers as the zones below),
    // and how high it sits in degrees (0 = ear height, 90 = straight up)
    ~place = (
        waterfall: [[-1.13, 1.59], 0],
        drips:     [[-0.77, 1.0], 10],
        rain:      [[-1.8, -1.0], 35],    // rain falls from above the storm square
        thunder:   [[-1.8, -1.0], 45],
        waves:     [[1.155, -1.035], 0],
        wind:      [[1.90, -1.66], 10],
        birds:     [[1.155, 1.0], 20]
    );

    ~calibFile = ~here !? { |dir| dir +/+ "soundscape-calibration.txt" };

    // Room calibration: the sweet spot, plus which way is "front" and "left", in tracking coordinates
    ~calib = (center: [0, 0], front: [1, 0], left: [0, 1]);
    if(~calibFile.notNil and: { File.exists(~calibFile) }, {
        ~calib = File.readAllString(~calibFile).interpret;
        "Loaded room calibration".postln;
    }, {
        "No room calibration yet: see the top of this file".postln;
    });

    // Converts a tracking position [x, z] to Kuiper's room coordinates [front, left] in meters
    ~toRoom = { |pos|
        var d = pos - ~calib[\center];
        [(d * ~calib[\front]).sum, (d * ~calib[\left]).sum]
    };

    // Tells Kuiper which direction one of its sources comes from
    ~aim = { |index, pos, elevation = 0, turn = 0|
        var r = ~toRoom.value(pos);
        ~kuiper.sendMsg("/source/aed", index,
            r[1].atan2(r[0]) + turn,     // azimuth in radians, positive = left (Kuiper's convention)
            elevation.degrad,
            max(r.squared.sum.sqrt, 0.1));
    };

    // Positions for every sound that stays in one place
    ~aimFixed = {
        [\waterfall, \drips, \rain, \thunder, \waves].do({ |key|
            ~aim.value(~ch[key], ~place[key][0], ~place[key][1]);
        });
        // wind: its two channels sit either side of the cliff
        ~aim.value(~ch[\wind],     ~place[\wind][0], ~place[\wind][1], 25.degrad);
        ~aim.value(~ch[\wind] + 1, ~place[\wind][0], ~place[\wind][1], -25.degrad);
        // mist: four channels around the upper ring, so it's above and all around you
        [0, 90, 180, -90].do({ |az, i|
            ~kuiper.sendMsg("/source/aed", ~ch[\mist] + i, az.degrad, 25.degrad, 1.5);
        });
    };

    // Birds: three copies, all from the flock when spread = 0, fanned out around you when spread = 1
    ~aimBirds = { |spread|
        [-1, 0, 1].do({ |side, i|
            ~aim.value(~ch[\birds] + i, ~place[\birds][0], ~place[\birds][1], side * spread * 120.degrad);
        });
    };

    // Calibration helper: stand on the spot, then run ~mark.value(\center) / (\front) / (\left)
    ~marks = ();
    ~mark = { |which|
        if(~pos.isNil, {
            "Nobody is being tracked right now".postln;
        }, {
            ~marks[which] = ~pos.copy;
            (which.asString ++ " marked at " ++ ~pos.round(0.01)).postln;
            if(~marks[\center].notNil and: { ~marks[\front].notNil } and: { ~marks[\left].notNil }, {
                var f = ~marks[\front] - ~marks[\center];
                var l = ~marks[\left] - ~marks[\center];
                f = f / f.squared.sum.sqrt;
                l = l - (f * (l * f).sum);   // make "left" exactly perpendicular to "front"
                l = l / l.squared.sum.sqrt;
                ~calib = (center: ~marks[\center], front: f, left: l);
                if(~calibFile.notNil, {
                    File.use(~calibFile, "w", { |file| file.write(~calib.asCompileString) });
                });
                ~aimFixed.value;
                "Room calibrated and saved".postln;
            });
        });
    };


    // Loading sound files
    ~load = { |name|
        var path = ~soundFolder ++ name;
        var chans = 1;
        if(File.exists(path), {
            SoundFile.use(path, { |f| chans = f.numChannels });
            // check if the file is mono (1) or stereo (2)
            (buf: Buffer.read(s, path), chans: chans)
        }, {
            ("MISSING FILE (skipped): " ++ name).postln;
            nil
        });
    };

    ~files = ();
    ~files[\birds]     = ~load.value("Birds2.wav");
    ~files[\leaves]    = ~load.value("leaves2.wav");
    ~files[\rain]      = ~load.value("RainSound2.wav");
    ~files[\drips]     = ~load.value("drip(slow)2.wav");
    ~files[\waterfall] = ~load.value("Waterfall2.wav");
    ~files[\waves]     = ~load.value("waves2.wav");
    ~files[\wind]      = ~load.value("wind2.wav");
    ~files[\thunder]   = ~load.value("Lighting2.wav");


    // Blueprint for sounds
    // Each blueprint is made twice: "1" for mono files, "2" for stereo files.
    // Every sound is a single point in the room now, so stereo files are folded down to mono;
    // Kuiper decides which speakers it comes out of.
    [1, 2].do({ |n|

        // plain looping sound: leaves, rain, drips, waterfall, waves
        SynthDef("loop" ++ n, { |buf, amp = 0, out = 0|
            var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), loop: 1);
            // plays the file over and over
            sig = if(n == 2, { sig.sum * 0.7 }, { sig });
            // stereo files: left + right mixed into one channel
            Out.ar(out, sig * Lag.kr(amp, 1.5));
            // volume glides over 1.5 sec, so sounds fade in/out instead of clicking
        }).add;

        // wind: two channels (Kuiper places them either side of the cliff),
        // plus an echo/space effect that grows near the cliff
        SynthDef("wind" ++ n, { |buf, amp = 0, echo = 0, out = 0|
            var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), loop: 1);
            sig = if(n == 1, { sig ! 2 }, { sig });
            sig = sig + (DelayC.ar(sig, 1, 0.45) * 0.4 * Lag.kr(echo, 1));
            // one repeat of the wind, 0.45 sec later
            sig = FreeVerb2.ar(sig[0], sig[1], Lag.kr(echo, 1), 0.9, 0.4);
            // big open-space reverb, more of it the closer you get to the cliff
            Out.ar(out, sig * Lag.kr(amp, 1.5));
        }).add;

        // birds: three copies of the recording, started at different points, each on its own
        // channel. Kuiper spreads them around you (see ~aimBirds)
        SynthDef("birds" ++ n, { |buf, amp = 0, out = 0|
            var sigs = [0, 0.33, 0.66].collect({ |offset|
                Mix(PlayBuf.ar(n, buf, BufRateScale.kr(buf),
                    startPos: BufFrames.kr(buf) * offset, loop: 1))
            });
            Out.ar(out, sigs * Lag.kr(amp, 1.5));
        }).add;

        // one-shot sound (lightning): plays once, then removes itself
        SynthDef("shot" ++ n, { |buf, amp = 1, out = 0|
            var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), doneAction: 2);
            sig = if(n == 2, { sig.sum * 0.7 }, { sig });
            Out.ar(out, sig * amp);
        }).add;
    });

    // the always-on mist: soft, high, airy noise with a slowly wandering volume
    SynthDef(\mist, { |amp = 0.3, out = 0|
        var sig = { PinkNoise.ar }.dup(4);
        // soft, natural hiss (four separate streams, one per mist channel)
        var ebb = LFNoise1.kr(0.08).range(0.3, 1);
        // slow volume drift, so it ebbs up and down (never fully silent)
        var drift = LFNoise1.kr(0.05).range(3500, 7000);
        // brightness slowly wanders in a high range
        sig = LPF.ar(sig, drift);
        // rounds off the harshest top end
        sig = HPF.ar(sig, 1500);
        // cuts the low and mid body, leaving a thin, airy sound
        Out.ar(out, sig * ebb * amp * 3 * 0.7);
        // the * 3 is makeup gain: the filters remove most of the noise's energy
        // the * 0.7 keeps four channels about as loud as the old two
    }).add;

    // the master volume: the both-hands silence + safety limiter, on every channel
    SynthDef(\sceneMaster, { |in, level = 1, out = 0|
        var sig = In.ar(in, ~numOuts);
        sig = sig * Lag.kr(level, 4);
        // level 0 or 1, glides over 4 sec = slow fade out / fade back in
        sig = Limiter.ar(sig, 0.8);
        // each channel is limited on its own
        Out.ar(out, sig);
    }).add;

    s.sync;
    "Sounds and blueprints loaded".postln;


    // Starting the sounds
    ~bus = Bus.audio(s, ~numOuts);
    // a private "mixing desk" with one channel per sound; everything goes here first, then through the master

    ~sceneGroup = Group.head(s);
    ~masterGroup = Group.after(~sceneGroup);
    ~master = Synth(\sceneMaster, [\in, ~bus], ~masterGroup);

    ~sc = ();   // holds every running sound so we can change its volume later

    ~start = { |key, defName, file|
        if(file.notNil, {
            ~sc[key] = Synth(defName ++ file[\chans],
                [\buf, file[\buf], \out, ~bus.index + ~ch[key]], ~sceneGroup);
        });
    };

    ~start.value(\birds,     "birds", ~files[\birds]);
    ~start.value(\leaves,    "loop",  ~files[\leaves]);
    ~start.value(\rain,      "loop",  ~files[\rain]);
    ~start.value(\drips,     "loop",  ~files[\drips]);
    ~start.value(\waterfall, "loop",  ~files[\waterfall]);
    ~start.value(\waves,     "loop",  ~files[\waves]);
    ~start.value(\wind,      "wind",  ~files[\wind]);
    // everything starts silent (amp = 0); the update loop below turns them up

    ~mist = Synth(\mist, [\out, ~bus.index + ~ch[\mist], \amp, ~vol[\mist]], ~sceneGroup);
    // always on. Tweak live with ~mist.set(\amp, 0.2)

    s.sync;
    ~aimFixed.value;
    ~aimBirds.value(0);


    // Helper and math
    ~near = { |pos, cx, cz, radius|
        (1 - (((pos[0] - cx).squared + (pos[1] - cz).squared).sqrt / radius)).clip(0, 1)
    };
    // closeness to a point: 1 when you're on it, 0 when you're a "radius" away or more

    ~inCell = { |key, pos, cx, cz, hx, hz|
        var margin = if(~cellOn[key] == true, ~buffer, 0);
        // if you're already in this square, its edges are pushed out a little
        var inside = ((pos[0] - cx).abs < (hx + margin))
            and: { (pos[1] - cz).abs < (hz + margin) };
        ~cellOn[key] = inside;
        // remember the answer for next time
        inside.binaryValue
    };
    // 1 if you're inside the square centred at (cx, cz), otherwise 0
    // hx and hz are half the square's width and height (squares are different sizes now)
    // "key" is just a name so each square can remember its own state

    ~set = { |key, amount|
        if(~sc[key].notNil, { ~sc[key].set(\amp, amount * ~vol[key]) });
    };
    // sets a sound's volume (skipped if its file is missing)

    ~strike = {
        var file = ~files[\thunder];
        if(file.notNil, {
            Synth("shot" ++ file[\chans],
                [\buf, file[\buf], \amp, ~vol[\thunder], \out, ~bus.index + ~ch[\thunder]], ~sceneGroup);
        });
        ~lastThunder = SystemClock.seconds;
        // note the time, so the cooldown knows when the next strike is allowed
    };


    // OSC receivers
    ~activeID = nil;    // the one person we're following
    ~pos = nil;         // their latest [x, z]
    ~hands = [0, 0];    // their latest [left, right]

    ~setHands = { |left, right|
        var new = [left, right].collect({ |v| if((v == 1) or: { v == true }, 1, 0) });
        // accepts 1/0 or true/false
        if(new != ~hands, { ("HANDS " ++ new).postln });
        // prints only when the hands change, so you can see messages arriving
        ~hands = new;
    };

    OSCdef(\scenePerson, { |msg|
        if(msg.size >= 4, {
            if(~activeID.isNil, { ~activeID = msg[1] });
            // nobody being followed yet: the first person to appear is it
            if(msg[1] == ~activeID, {
                ~pos = [msg[2] * ~flipX, msg[3] * ~flipZ];
                // master_enhanced.py also sends the hands: /person id x z left right
                if(msg.size >= 6, { ~setHands.value(msg[4], msg[5]) });
            });
            // messages about anyone else are ignored
        });
    }, '/person', recvPort: NetAddr.langPort);

    OSCdef(\scenePeople, { |msg|
        if(~activeID.notNil and: { msg[1..].includes(~activeID).not }, {
            ~activeID = nil;
            ~pos = nil;
            ~hands = [0, 0];
            ~cellOn = ();
            // our person left: forget them, the next person to send data takes over
        });
    }, '/people', recvPort: NetAddr.langPort);

    OSCdef(\sceneHands, { |msg|
        if(msg.size >= 4, {
            ~setHands.value(msg[2], msg[3]);
        }, {
            ("Unexpected /hand message: " ++ msg).postln;
        });
        // no ID check: we only follow one person, so any hand message counts
    }, '/hand', recvPort: NetAddr.langPort);


    // Updating the loop
    // 20 times a second: look at where the person is, then set every volume
    ~speed = 0;
    ~prev = nil;
    ~armed = true;   // true = the next time you enter the storm square, lightning can fire
    ~tick = 0;

    ~loop = Routine({
        loop {
            var pos, move, storm, cliff, both, flock, room;

            pos = ~pos;   // just the one person's position (or nil if nobody)

            if(pos.notNil, {

                // how fast the person is moving (smoothed so jitter doesn't count)
                if(~prev.notNil, {
                    ~speed = (~speed * 0.8)
                        + (((pos - ~prev).squared.sum.sqrt / 0.05) * 0.2);
                });
                ~prev = pos;
                move = ((~speed - ~moveMin) / ~moveRange).clip(0, 1);
                // 0 = standing still, 1 = walking briskly

                // top-left: drips start on entry, waterfall builds toward the corner
                ~set.value(\waterfall, ~near.value(pos, -1.13, 1.59, 1.0));
                // louder as you approach the corner (-1.13, 1.59)
                ~set.value(\drips, ~inCell.value(\tl, pos, -0.77, 1.0, 0.36, 0.59));

                // top-middle, middle-left, middle-right, bottom-middle: leaves, only while moving
                ~set.value(\leaves,
                    max(
                        max(~inCell.value(\tm, pos, -0.77, 0, 0.36, 0.41),
                            ~inCell.value(\ml, pos, 0, 1.0, 0.41, 0.59)),
                        max(~inCell.value(\mr, pos, 0, -1.035, 0.41, 0.625),
                            ~inCell.value(\bm, pos, 1.155, 0, 0.745, 0.41))
                    ) * move);

                // leaves are your own footsteps, so they come from where you are.
                // Close to the sweet spot the direction jumps around, so it holds still there.
                room = ~toRoom.value(pos);
                if(room.squared.sum.sqrt > 0.5, { ~aim.value(~ch[\leaves], pos) });

                // top-right: rain on entry, and lightning the moment you step in
                storm = ~inCell.value(\tr, pos, -1.8, -1.0, 0.45, 0.45);
                ~set.value(\rain, storm);
                if((storm == 1) and: { ~armed } and: { (SystemClock.seconds - ~lastThunder) > ~thunderGap }, {
                    ~armed = false;
                    ~strike.value;
                });
                if(storm == 0, { ~armed = true });
                // lightning re-arms once you've left the square

                // bottom-left: birds, surrounding you near the flock's centre (1.155, 1.0)
                flock = ~near.value(pos, 1.155, 1.0, 1.0);
                ~set.value(\birds, flock);
                ~aimBirds.value(flock);

                // bottom-right: waves on entry, heavy windy echo near the cliff corner (1.90, -1.66)
                ~set.value(\waves, ~inCell.value(\br, pos, 1.155, -1.035, 0.745, 0.625));
                cliff = ~near.value(pos, 1.90, -1.66, 1.5);
                ~set.value(\wind, cliff.squared);
                // squared so wind only gets heavy when you're close to the cliff
                if(~sc[\wind].notNil, { ~sc[\wind].set(\echo, cliff) });

            }, {
                // nobody in the space: everything goes quiet (mist stays)
                ~prev = nil;
                ~speed = 0;
                ~cellOn = ();
                [\waterfall, \drips, \leaves, \rain, \birds, \waves, \wind]
                    .do({ |k| ~set.value(k, 0) });
            });

            // both hands raised = fade everything out (including the mist)
            both = (~hands[0] == 1) and: { ~hands[1] == 1 };
            ~master.set(\level, if(both, 0, 1));

            // every 2 seconds, send the fixed positions again, in case Kuiper was restarted
            ~tick = ~tick + 1;
            if(~tick % 40 == 0, { ~aimFixed.value });

            0.05.wait;
        }
    }).play(SystemClock);

    "SOUNDSCAPE READY (sending positions to Kuiper on port 6666)".postln;

}).play(SystemClock);
)
