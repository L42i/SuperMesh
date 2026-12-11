(
s = Server.default;

// Kuiper: every sound gets its own pair of output channels, and Kuiper places them in the room.
// If the server is already running, run s.quit before this block so it boots with 18 outputs.
s.options.numOutputBusChannels = 18;        // 9 sounds x 2 channels
"SC_JACK_DEFAULT_OUTPUTS".setenv("kuiper");  // our outputs go to Kuiper, not straight to the speakers

s.waitForBoot({
    Routine({

        // Removing old synths
        if(~loop.notNil, { ~loop.stop });
        s.freeAll;
        // removes any old sounds still playing, so nothing gets "stuck" on
        s.sync;

        // Settings
        ~soundFolder = "/home/l42i/Documents/SuperMesh/concepts/sounds/";
        // folder where your .wav files live (keep the slash at the end)

        ~flipX = 1;   // set to -1 if left/right feels mirrored
        ~flipZ = 1;   // set to -1 if top/bottom feels swapped

        // Kuiper
        ~kuiper = NetAddr("127.0.0.1", 6666);   // Kuiper's OSC port
        ~center = [0, 0];   // where the sweet spot (middle of the speakers) is, in tracking coordinates
        ~turn = 0;          // degrees: rotate this until the waterfall comes from the right corner
        ~pair = (           // which two output channels each sound uses (= Kuiper sources)
            birds: 0, leaves: 2, rain: 4, drips: 6, waterfall: 8,
            waves: 10, wind: 12, thunder: 14, mist: 16
        );

        // points a sound's two channels at a spot in the room, slightly apart like a stereo pair
        ~aim = { |key, x, z, width = 15|
            var az = (z - ~center[1]).atan2(x - ~center[0]) + ~turn.degrad;
            ~kuiper.sendMsg("/source/aed", ~pair[key], az + width.degrad, 0, 1.5);
            ~kuiper.sendMsg("/source/aed", ~pair[key] + 1, az - width.degrad, 0, 1.5);
        };

        ~moveMin = 0.1;     // how fast you must move before leaves start
        ~moveRange = 0.6;   // how much faster until leaves are at full volume

        ~buffer = 0.15;       // how far past a square's edge you must go before its sound switches off
        ~cellOn = ();         // remembers which squares you're currently "in"

        ~stormArea = [-1.8, -1.0, 1, 1];
        // heavy rain AND lightning area: [centre x, centre z, half-width, half-height]
        // = x from -2.3 to -1.3, z from 0.5 to 1.5
        // (original top-right square from your image would be [-0.77, -1.035, 0.36, 0.625])
        ~stormDelay = 3;       // seconds you must stay in the storm area before lightning
        ~stormTimer = 0;       // counts how long you've been in the storm area
        ~stormDone = false;    // true once lightning has fired during this visit

        ~vol = (            // volume of each sound, 0 to 1
            birds: 0.6, leaves: 0.5, rain: 0.9, drips: 0.5, waterfall: 0.7,
            waves: 0.6, wind: 0.7, thunder: 1.0, mist: 0.15
        );


        // Sound file load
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
        if(~files[\thunder].isNil, {
            ~files[\thunder] = ~load.value("Lightning2.wav");
            // second try, in case the file is spelled "Lightning2"
        });


        // Sound Blueprints
        // Each blueprint is made twice: "1" for mono files, "2" for stereo files
        [1, 2].do({ |n|

            // plain looping sound: leaves, rain, drips, waterfall, waves
            SynthDef("loop" ++ n, { |buf, amp = 0, out = 0|
                var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), loop: 1);
                sig = if(n == 1, { sig ! 2 }, { sig });
                // mono files get copied to left + right
                Out.ar(out, sig * Lag.kr(amp, 1.5));
                // volume glides over 1.5 sec, so sounds fade in/out instead of clicking
            }).add;

            // wind: plus an echo/space effect that grows near the cliff
            SynthDef("wind" ++ n, { |buf, amp = 0, echo = 0, out = 0|
                var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), loop: 1);
                sig = if(n == 1, { sig ! 2 }, { sig });
                sig = sig + (DelayC.ar(sig, 1, 0.45) * 0.4 * Lag.kr(echo, 1));
                sig = FreeVerb2.ar(sig[0], sig[1], Lag.kr(echo, 1), 0.9, 0.4);
                Out.ar(out, sig * Lag.kr(amp, 1.5));
            }).add;

            // birds: three copies started at different points, spread around you
            SynthDef("birds" ++ n, { |buf, amp = 0, spread = 0, out = 0|
                var sigs = [0, 0.33, 0.66].collect({ |offset|
                    Mix(PlayBuf.ar(n, buf, BufRateScale.kr(buf),
                        startPos: BufFrames.kr(buf) * offset, loop: 1))
                });
                var sig = Splay.ar(sigs, Lag.kr(spread, 1));
                Out.ar(out, sig * Lag.kr(amp, 1.5));
            }).add;

            // one-shot sound (lightning): plays once, then removes itself
            SynthDef("shot" ++ n, { |buf, amp = 1, out = 0|
                var sig = PlayBuf.ar(n, buf, BufRateScale.kr(buf), doneAction: 2);
                sig = if(n == 1, { sig ! 2 }, { sig });
                Out.ar(out, sig * amp);
            }).add;
        });

        // the always-on mist: soft, high, airy noise with a slowly wandering volume
        SynthDef(\mist, { |amp = 0.15, out = 0|
            var sig = { PinkNoise.ar }.dup(2);
            var ebb = LFNoise1.kr(0.08).range(0.3, 1);
            var drift = LFNoise1.kr(0.05).range(3500, 7000);
            sig = LPF.ar(sig, drift);
            sig = HPF.ar(sig, 1500);
            Out.ar(out, sig * ebb * amp * 3);
            // the * 3 is makeup gain: the filters remove most of the noise's energy
        }).add;

        // the master volume: EVERYTHING goes through this, including mist and birds
        SynthDef(\sceneMaster, { |in, level = 1, out = 0|
            var sig = In.ar(in, 18);
            sig = sig * Lag.kr(level, 3);
            // level 0 or 1, glides over 3 sec = slow fade out / fade back in
            sig = Limiter.ar(sig, 0.8);
            Out.ar(out, sig);
        }).add;

        s.sync;
        "Sounds and blueprints loaded".postln;


        // Starting the sounds
        ~bus = Bus.audio(s, 18);
        // a private "mixing channel": every sound goes here first, then through the master

        ~sceneGroup = Group.head(s);
        ~masterGroup = Group.after(~sceneGroup);
        ~master = Synth(\sceneMaster, [\in, ~bus], ~masterGroup);

        ~sc = ();   // holds every running sound so we can change its volume later

        ~start = { |key, defName, file|
            if(file.notNil, {
                ~sc[key] = Synth(defName ++ file[\chans],
                    [\buf, file[\buf], \out, ~bus.index + ~pair[key]], ~sceneGroup);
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

        ~mist = Synth(\mist, [\out, ~bus.index + ~pair[\mist], \amp, ~vol[\mist]], ~sceneGroup);
        // always on (also goes through the master). Tweak live with ~mist.set(\amp, 0.1)

        s.sync;

        // Tell Kuiper where each sound comes from (same spots as the zones below)
        ~aim.value(\waterfall, -1.13, 1.59);
        ~aim.value(\drips, -0.77, 1.0);
        ~aim.value(\rain, ~stormArea[0], ~stormArea[1]);
        ~aim.value(\thunder, ~stormArea[0], ~stormArea[1]);
        ~aim.value(\birds, 1.155, 1.0);
        ~aim.value(\waves, 1.155, -1.035);
        ~aim.value(\wind, 1.90, -1.66);
        ~aim.value(\leaves, ~center[0] + 1, ~center[1], 90);   // no single spot: wide left/right
        ~aim.value(\mist, ~center[0] + 1, ~center[1], 90);     // all around: wide left/right


        // Math
        ~near = { |pos, cx, cz, radius|
            (1 - (((pos[0] - cx).squared + (pos[1] - cz).squared).sqrt / radius)).clip(0, 1)
        };
        // closeness to a point: 1 when you're on it, 0 when you're a "radius" away or more

        ~inCell = { |key, pos, cx, cz, hx, hz|
            var margin = if(~cellOn[key] == true, ~buffer, 0);
            var inside = ((pos[0] - cx).abs < (hx + margin))
                and: { (pos[1] - cz).abs < (hz + margin) };
            ~cellOn[key] = inside;
            inside.binaryValue
        };
        // 1 if you're inside the square centred at (cx, cz), otherwise 0

        ~set = { |key, amount|
            if(~sc[key].notNil, { ~sc[key].set(\amp, amount * ~vol[key]) });
        };

        ~strike = {
            var file = ~files[\thunder];
            if(file.notNil, {
                Synth("shot" ++ file[\chans],
                    [\buf, file[\buf], \amp, ~vol[\thunder], \out, ~bus.index + ~pair[\thunder]], ~sceneGroup);
                "LIGHTNING".postln;
            }, {
                "Lightning file not loaded".postln;
            });
        };


        // OSC receiver
        ~activeID = nil;
        ~pos = nil;
        ~hands = [0, 0];

        OSCdef(\scenePerson, { |msg|
            if(msg.size >= 4, {
                if(~activeID.isNil, { ~activeID = msg[1] });
                if(msg[1] == ~activeID, {
                    ~pos = [msg[2] * ~flipX, msg[3] * ~flipZ];
                });
            });
        }, '/person', recvPort: NetAddr.langPort);

        OSCdef(\scenePeople, { |msg|
            if(~activeID.notNil and: { msg[1..].includes(~activeID).not }, {
                ~activeID = nil;
                ~pos = nil;
                ~hands = [0, 0];
                ~cellOn = ();
                ~master.set(\level, 1);
                // person left: make sure the volume is back up for the next person
            });
        }, '/people', recvPort: NetAddr.langPort);

        OSCdef(\sceneHands, { |msg|
            var l, r, new;
            if(msg.size >= 6, {
                l = if((msg[4] == 1) or: { msg[4] == true }, 1, 0);
                r = if((msg[5] == 1) or: { msg[5] == true }, 1, 0);
                new = [l, r];
                if(new != ~hands, { ("HANDS " ++ new).postln });
                ~hands = new;
                ~master.set(\level, if((l == 1) and: { r == 1 }, 0, 1));
                // fade everything (mist included) the moment both hands are up
            }, {
                ("Unexpected /hand message: " ++ msg).postln;
            });
        }, '/person', recvPort: NetAddr.langPort);


        // Update the loop
        // 20 times a second: look at where the person is, then set every volume
        ~speed = 0;
        ~prev = nil;

        ~loop = Routine({
            loop {
                var pos, move, storm, cliff, both;

                pos = ~pos;

                if(pos.notNil, {

                    // how fast the person is moving (smoothed so jitter doesn't count)
                    if(~prev.notNil, {
                        ~speed = (~speed * 0.8)
                            + (((pos - ~prev).squared.sum.sqrt / 0.05) * 0.2);
                    });
                    ~prev = pos;
                    move = ((~speed - ~moveMin) / ~moveRange).clip(0, 1);

                    // top-left: drips start on entry, waterfall builds toward the corner
                    ~set.value(\waterfall, ~near.value(pos, -1.13, 1.59, 1.0));
                    ~set.value(\drips, ~inCell.value(\tl, pos, -0.77, 1.0, 0.36, 0.59));

                    // leaves, only while moving
                    ~set.value(\leaves,
                        max(
                            max(~inCell.value(\tm, pos, -0.77, 0, 0.36, 0.41),
                                ~inCell.value(\ml, pos, 0, 1.0, 0.41, 0.59)),
                            max(~inCell.value(\mr, pos, 0, -1.035, 0.41, 0.625),
                                ~inCell.value(\bm, pos, 1.155, 0, 0.745, 0.41))
                        ) * move);

                    // storm area: heavy rain on entry, lightning once after 3 seconds
                    // the rain and the lightning both use this ONE value, so they are the same area
                    storm = ~inCell.value(\tr, pos,
                        ~stormArea[0], ~stormArea[1], ~stormArea[2], ~stormArea[3]);
                    ~set.value(\rain, storm);
                    if((storm == 1) and: { ~stormTimer == 0 }, { "ENTERED STORM AREA".postln });
                    if(storm == 1, { ~stormTimer = ~stormTimer + 0.05 }, { ~stormTimer = 0 });
                    if((~stormTimer >= ~stormDelay) and: { ~stormDone.not }, {
                        ~stormDone = true;
                        ~strike.value;
                    });
                    if(storm == 0, { ~stormDone = false });
                    // leaving the area resets both the timer and the "already fired" flag

                    // birds: surround you near the flock's centre (1.155, 1.0)
                    ~set.value(\birds, ~near.value(pos, 1.155, 1.0, 1.0));
                    if(~sc[\birds].notNil, {
                        ~sc[\birds].set(\spread, ~near.value(pos, 1.155, 1.0, 1.0));
                    });

                    // waves on entry, heavy windy echo near the cliff corner (1.90, -1.66)
                    ~set.value(\waves, ~inCell.value(\br, pos, 1.155, -1.035, 0.745, 0.625));
                    cliff = ~near.value(pos, 1.90, -1.66, 1.5);
                    ~set.value(\wind, cliff.squared);
                    if(~sc[\wind].notNil, { ~sc[\wind].set(\echo, cliff) });

                }, {
                    ~prev = nil;
                    ~speed = 0;
                    ~cellOn = ();
                    ~stormTimer = 0;
                    ~stormDone = false;
                    [\waterfall, \drips, \leaves, \rain, \birds, \waves, \wind]
                        .do({ |k| ~set.value(k, 0) });
                });

                // both hands raised = master volume to 0 (everything, including mist)
                both = (~hands[0] == 1) and: { ~hands[1] == 1 };
                ~master.set(\level, if(both, 0, 1));

                0.05.wait;
            }
        }).play(SystemClock);

        "SOUNDSCAPE READY".postln;

    }).play(SystemClock);
});
)
