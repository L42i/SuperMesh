(
s = Server.default;

// Kuiper: every sound gets its own pair of output channels, and Kuiper places them in the room.
// Start Kuiper first. If the server is already running, run s.quit before this block.
s.options.numOutputBusChannels = 18;        // 9 sounds x 2 channels
"SC_JACK_DEFAULT_OUTPUTS".setenv("kuiper");  // our outputs go to Kuiper, not straight to the speakers

s.waitForBoot({
    Routine({

        // Settings
        ~soundFolder = "/Users/sunidhitumuluru/Downloads/Sounds/";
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
        ~thunderGap = 3;      // minimum seconds between lightning strikes
        ~cellOn = ();         // remembers which squares you're currently "in"
