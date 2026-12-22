import AVFoundation
import UIKit

/// Soft, original action sounds (Resources/Sounds, made by models/make_sounds.py).
/// Sounds only ever start from a tap: an action, "Again" repeating that action, or picking
/// an animal, colour or extra. Uses the ambient category, so the silent switch mutes them
/// and other audio keeps playing. The speaker button turns them off (remembered).
final class SoundBoard {
    static let shared = SoundBoard()
    static let storageKey = "figureShelf.sound"

    private var players: [String: AVAudioPlayer] = [:]
    private var current: AVAudioPlayer?

    var enabled: Bool {
        UserDefaults.standard.object(forKey: Self.storageKey) as? Bool ?? true
    }

    private init() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let vehicles = ["car", "truck", "bike", "snow", "digger", "jet", "plane", "heli", "boat",
                        "train", "sub", "tractor", "bus", "forklift", "cable", "rover", "airship"].map { "run_" + $0 }
        let servos = ["dance", "jump", "run", "wave", "spin"].map { "anim_" + $0 }
        let dinos = ["dance", "jump", "run", "wave", "fly"].map { "dino_" + $0 }
        let dances = ["dino", "robot", "creature"].map { "dance_" + $0 }   // models/make_dance_music.py
        let seas = ["jump", "run", "wave"].map { "sea_" + $0 }            // models/new10dino/make_sea_sounds.py
        for name in ["dance", "jump", "run", "spin", "wave", "pop"] + vehicles + servos + dinos + dances + seas {
            guard let url = Bundle.main.url(forResource: "sfx_" + name, withExtension: "m4a"),
                  let player = try? AVAudioPlayer(contentsOf: url) else { continue }
            player.prepareToPlay()
            players[name] = player
        }
    }

    /// Starts the sound for an action from the beginning (nil just fades out what plays).
    /// `repeating`: "Again" is repeating the move, so a long dance tune keeps going.
    /// `vehicle`: robots run as a vehicle, with its own soft engine sound.
    /// `animatronic`: servo clicks (and a calliope for dance) instead of the soft sounds.
    /// `dinosaur`: a soft "rawr" for dance, padded footsteps for run;
    /// `flyer` (Pteranodon) whooshes its wings on run instead; `swimmer` (the sea reptiles and
    /// Megalodon) gets gentle water swishes and splashes instead of the rawr and footsteps.
    /// `danceMusic`: the dance tune for the figure's kind ("dino", "robot", "creature";
    /// nil = animals' marimba, animatronics keep their calliope).
    func play(_ action: FigureAction?, vehicle: String? = nil, animatronic: Bool = false,
              dinosaur: Bool = false, flyer: Bool = false, swimmer: Bool = false, danceMusic: String? = nil,
              animal: Animal? = nil, repeating: Bool = false) {
        guard enabled, let action else { fadeOutCurrent(); return }
        var name = action == .run && vehicle != nil ? "run_" + vehicle!
            : (animatronic ? "anim_" + action.rawValue : action.rawValue)
        if dinosaur {
            name = action == .run && flyer ? "dino_fly" : "dino_" + action.rawValue
            if swimmer, players["sea_" + action.rawValue] != nil { name = "sea_" + action.rawValue }
            if players[name] == nil { name = action.rawValue }   // spin keeps the usual whoosh
        }
        // Each kind of figure dances to its own music.
        if action == .dance, let kind = danceMusic, players["dance_" + kind] != nil {
            name = "dance_" + kind
        }
        // Every figure waves the same way: a calm spoken "Hello!", or a soft two-note chime when the
        // spoken names are off. "Again" keeps waving without saying it over and over.
        if action == .wave {
            if repeating { return }
            let hello = speaks ? "hello_heart" : "hello_chime"
            if let player = helloPlayer(hello) {
                if player === current, player.isPlaying { return }   // a friend waving back at the same moment
                hushName()
                name = hello
            }
        }
        guard let player = players[name] else { fadeOutCurrent(); return }
        // "Again": a dance tune longer than the dance (16 s) carries on instead of starting over.
        // Only dances: a robot's vehicle run is also longer than 4 s but must restart with its move.
        let isLong = action == .dance && player.duration > action.duration + 1
        if repeating, isLong, player === current, player.isPlaying { return }
        fadeOutCurrent()
        player.numberOfLoops = isLong ? -1 : 0
        player.currentTime = 0
        player.volume = 0
        player.play()
        player.setVolume(0.8, fadeDuration: 0.08)
        current = player
    }

    /// The hello is loaded the first time it is needed.
    private func helloPlayer(_ name: String) -> AVAudioPlayer? {
        if let player = players[name] { return player }
        guard let url = Bundle.main.url(forResource: "sfx_" + name, withExtension: "m4a"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player.prepareToPlay()
        players[name] = player
        return player
    }

    /// A very quiet pop when something is chosen.
    func pop() {
        guard enabled, let player = players["pop"] else { return }
        player.currentTime = 0
        player.volume = 0.35
        player.play()
    }

    /// Gentle interface sounds rendered from Bencho's free (MIT) recipes, see
    /// Resources/Sounds/BENCHO-LICENSE.txt and make_bencho_sounds.py. Only positive, soft sounds:
    /// nothing here means "no" or "wrong".
    enum UISound: String, CaseIterable {
        case plop, wisp, whisk, drape, glide, landed, perk, tick, step, hail, float, latch, drift
    }
    private lazy var uiPlayers: [UISound: AVAudioPlayer] = {
        var all: [UISound: AVAudioPlayer] = [:]
        for sound in UISound.allCases {
            guard let url = Bundle.main.url(forResource: "bencho_" + sound.rawValue, withExtension: "wav"),
                  let player = try? AVAudioPlayer(contentsOf: url) else { continue }
            player.prepareToPlay()
            all[sound] = player
        }
        return all
    }()

    /// Plays a short interface sound (after a tap) on top of whatever action sound plays.
    func ui(_ sound: UISound, volume: Float = 0.45) {
        guard enabled, let player = uiPlayers[sound] else { return }
        player.currentTime = 0
        player.volume = volume
        player.play()
    }

    // MARK: - Saying a figure's name

    /// The parents' switch for the spoken names (on unless turned off).
    static let namesKey = "figureShelf.names"
    /// Spoken names and the spoken hello: on, and VoiceOver is not already talking.
    private var speaks: Bool {
        (UserDefaults.standard.object(forKey: Self.namesKey) as? Bool ?? true) && !UIAccessibility.isVoiceOverRunning
    }
    private var namePlayer: AVAudioPlayer?
    private var nameTurn = 0

    /// Says the figure's name in a calm voice (Resources/Sounds/name_<figure>.m4a, "Heart" from the
    /// Kokoro voice model). Only after a tap on a figure, just behind the soft plop. A quick next tap
    /// replaces the name, so names never pile up. Quiet when VoiceOver already reads the names.
    func sayName(of animal: Animal) {
        hushName()
        guard enabled, speaks,
              let url = Bundle.main.url(forResource: "name_" + animal.rawValue, withExtension: "m4a"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.volume = 0.8
        player.prepareToPlay()
        let turn = nameTurn
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.nameTurn == turn, self.enabled else { return }
            self.namePlayer = player
            player.play()
        }
    }

    /// Fades out a name that is being said and drops one that is about to start.
    func hushName() {
        nameTurn += 1
        guard let old = namePlayer else { return }
        namePlayer = nil
        old.setVolume(0, fadeDuration: 0.1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { old.stop() }
    }

    /// Called when the speaker button turns sounds off.
    func stopAll() {
        fadeOutCurrent()
        hushName()
    }

    private func fadeOutCurrent() {
        guard let old = current else { return }
        current = nil
        old.setVolume(0, fadeDuration: 0.15)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) { [weak self] in
            if self?.current !== old { old.stop() }
        }
    }
}
