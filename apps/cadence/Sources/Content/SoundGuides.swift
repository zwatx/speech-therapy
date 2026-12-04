import Foundation

/// Kid-friendly placement cues for every sound Cadence practices, written in the style of
/// standard speech-language placement cues (lips, teeth, tongue tip/back, voice, airflow).
/// All practice wording lives here so it can be reviewed in one place.
nonisolated struct SoundGuide: Sendable {
  enum Voice: Sendable { case on, off }

  let soundID: String
  /// One or two sentences: how to make the sound.
  let howTo: String
  let voice: Voice
  /// Short words for the three placement parts shown under the diagram.
  let lips: String
  let tongue: String
  let air: String
}

nonisolated enum SoundGuides {
  static func guide(for soundID: String) -> SoundGuide {
    all[soundID] ?? SoundGuide(
      soundID: soundID, howTo: "Listen to the example, then say it slowly.", voice: .on,
      lips: "", tongue: "", air: "")
  }

  static let all: [String: SoundGuide] = Dictionary(
    uniqueKeysWithValues: list.map { ($0.soundID, $0) })

  private static let list: [SoundGuide] = [
    SoundGuide(
      soundID: "b", howTo: "Press your lips together, then pop them open with your voice on.",
      voice: .on, lips: "Pressed together, then pop", tongue: "Resting", air: "Voice on, small pop"
    ),
    SoundGuide(
      soundID: "p", howTo: "Press your lips together, then pop them open with a puff of air.",
      voice: .off, lips: "Pressed together, then pop", tongue: "Resting",
      air: "Voice off, a puff of air"),
    SoundGuide(
      soundID: "m", howTo: "Close your lips and hum. Your lips should tickle.", voice: .on,
      lips: "Closed", tongue: "Resting", air: "Hum through your nose"),
    SoundGuide(
      soundID: "t",
      howTo: "Tap your tongue tip on the bumpy spot just behind your top teeth. Quick and quiet.",
      voice: .off, lips: "Relaxed", tongue: "Tip taps behind the top teeth",
      air: "Voice off, a tiny puff"),
    SoundGuide(
      soundID: "d", howTo: "Tap your tongue tip behind your top teeth with your voice on.",
      voice: .on, lips: "Relaxed", tongue: "Tip taps behind the top teeth", air: "Voice on"),
    SoundGuide(
      soundID: "n", howTo: "Hold your tongue tip behind your top teeth and hum through your nose.",
      voice: .on, lips: "Open a little", tongue: "Tip up behind the top teeth",
      air: "Hum through your nose"),
    SoundGuide(
      soundID: "k",
      howTo: "Keep your tongue tip down and lift the back of your tongue. Make a quiet little cough.",
      voice: .off, lips: "Open a little", tongue: "Tip down, back of the tongue up",
      air: "Voice off, a quick puff"),
    SoundGuide(
      soundID: "g",
      howTo: "Tongue tip down, back of the tongue up, voice on, like a little gulp.", voice: .on,
      lips: "Open a little", tongue: "Tip down, back of the tongue up", air: "Voice on"),
    SoundGuide(
      soundID: "f", howTo: "Rest your top teeth on your bottom lip and blow gently.", voice: .off,
      lips: "Top teeth on the bottom lip", tongue: "Resting", air: "Voice off, steady air"),
    SoundGuide(
      soundID: "v",
      howTo: "Top teeth on your bottom lip, then blow with your voice on so it buzzes.",
      voice: .on, lips: "Top teeth on the bottom lip", tongue: "Resting",
      air: "Voice on, it buzzes"),
    SoundGuide(
      soundID: "s",
      howTo:
        "Teeth close together, a little smile, tongue tip behind your teeth. Blow a thin snake hiss down the middle.",
      voice: .off, lips: "A little smile", tongue: "Tip just behind the teeth, not between",
      air: "Voice off, a thin hiss"),
    SoundGuide(
      soundID: "z", howTo: "Make the snake S, then turn your voice on so it buzzes like a bee.",
      voice: .on, lips: "A little smile", tongue: "Tip just behind the teeth, not between",
      air: "Voice on, a buzzy hiss"),
    SoundGuide(
      soundID: "sh",
      howTo: "Push your lips forward into a round shape, teeth close, and blow quiet air, like shushing a baby.",
      voice: .off, lips: "Rounded and pushed forward", tongue: "Pulled back a little",
      air: "Voice off, wide soft air"),
    SoundGuide(
      soundID: "ch",
      howTo: "Tongue up behind your top teeth, lips round, then let go with a quick sneeze: ch!",
      voice: .off, lips: "Rounded and pushed forward", tongue: "Up, then lets go",
      air: "Voice off, a quick burst"),
    SoundGuide(
      soundID: "j",
      howTo: "Like CH, but with your voice on: tongue up, lips round, then let go with a buzz.",
      voice: .on, lips: "Rounded and pushed forward", tongue: "Up, then lets go",
      air: "Voice on, a quick burst"),
    SoundGuide(
      soundID: "l",
      howTo: "Lift your tongue tip to the bumpy spot behind your top teeth and let your voice flow around it.",
      voice: .on, lips: "Open and relaxed", tongue: "Tip up behind the top teeth",
      air: "Voice on, flows around the sides"),
    SoundGuide(
      soundID: "r",
      howTo:
        "Pull your tongue back so the tip doesn't touch anything, and round your lips just a little. Growl like a pirate: rrr.",
      voice: .on, lips: "Just a little round", tongue: "Pulled back, tip floating",
      air: "Voice on, a long growl"),
    SoundGuide(
      soundID: "w", howTo: "Round your lips into a small circle, then open them as you say the word.",
      voice: .on, lips: "Small circle, then open", tongue: "Back of the tongue up a little",
      air: "Voice on"),
    SoundGuide(
      soundID: "y",
      howTo: "Smile, lift the middle of your tongue toward the roof of your mouth, and glide into the word.",
      voice: .on, lips: "A little smile", tongue: "Middle of the tongue up",
      air: "Voice on, glide"),
    SoundGuide(
      soundID: "h", howTo: "Open your mouth and breathe out, like fogging up a window.",
      voice: .off, lips: "Open", tongue: "Resting", air: "Voice off, warm breath"),
    SoundGuide(
      soundID: "th",
      howTo: "Let your tongue tip peek out between your teeth and blow quiet air.", voice: .off,
      lips: "Open a little", tongue: "Tip peeks between the teeth", air: "Voice off, soft air"),
    SoundGuide(
      soundID: "voiced-th",
      howTo: "Tongue tip peeking between your teeth, then turn your voice on so it buzzes.",
      voice: .on, lips: "Open a little", tongue: "Tip peeks between the teeth",
      air: "Voice on, it buzzes"),
    SoundGuide(
      soundID: "ng",
      howTo: "Lift the back of your tongue and hum through your nose, like the end of “sing.”",
      voice: .on, lips: "Open a little", tongue: "Back of the tongue up",
      air: "Hum through your nose"),
    SoundGuide(
      soundID: "zh",
      howTo: "Lips round like SH, but turn your voice on so it buzzes, like the middle of “treasure.”",
      voice: .on, lips: "Rounded and pushed forward", tongue: "Pulled back a little",
      air: "Voice on, a soft buzz"),
  ]

  /// A tip for a specific error. Falls back to the sound's own placement cue.
  static func tip(for soundID: String, verdict: Verdict, pattern: String?, heardPhone: String?)
    -> String
  {
    let guide = guide(for: soundID)
    switch pattern {
    case "gliding":
      if soundID == "r" {
        return "Pull your tongue back so the tip floats, and keep your lips only a little round, not a tight W circle."
      }
      if soundID == "l" {
        return "Lift your tongue tip up to the bumpy spot behind your top teeth before you start."
      }
    case "fronting":
      return "That sound moved to the front. Hold your tongue tip down behind your bottom teeth and lift the back of your tongue instead."
    case "stopping":
      switch soundID {
      case "s", "z": return "Make it long and stretchy first, like sssss, then say the word."
      case "f", "v": return "Teeth on your lip, and let the air keep going, like fffff."
      case "th", "voiced-th": return "Let your tongue peek out and keep the air flowing, like thhhh."
      case "sh", "zh": return "Round your lips and let the air keep flowing, like shhhh."
      default: return "Let the air keep flowing. Stretch the sound out, then say the word."
      }
    case "lisp_interdental":
      return "Your tongue peeked out. Keep it just behind your teeth, teeth close, and blow down the middle."
    case "lisp_lateral":
      return "The air slipped out the sides. Smile a little, keep your tongue tip behind your teeth, and blow straight down the middle."
    case "th_fronting":
      return "That came out like F. Instead of teeth on your lip, let your tongue tip peek between your teeth."
    case "voicing":
      return guide.voice == .on
        ? "Touch your throat. For this sound it should buzz, so turn your voice on."
        : "Touch your throat. For this sound it should stay quiet, just air, no buzz."
    case "cluster_reduction":
      return "One sound got skipped. Say the word slowly, sound by sound, then speed up."
    case "deletion":
      return "The sound went missing. Say the word slowly and make that sound a bit longer."
    default:
      break
    }
    if verdict == .omission {
      return "The sound went missing. Say the word slowly and make that sound a bit longer."
    }
    return guide.howTo
  }
}
