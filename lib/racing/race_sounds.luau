--!nonstrict
-- Sound effects for street_race_creator.luau: original tones made for this mod
-- (lib/racing/sounds/*.wav, 44.1 kHz 16-bit mono), played with vise.audio.play.
--
-- vise.audio.play is Windows' PlaySoundW (read from VISE 0.4.0's
-- vise-luau.asi: SND_FILENAME | SND_ASYNC | SND_NODEFAULT), so it never holds
-- the game up, but it plays ONE sound at a time: a new one cuts the last. The
-- cues are short and spaced for that. There is no volume control: the files
-- peak at about half scale.
--
--   local Sound = require("racing/race_sounds")(settings, log)
--   Sound.play("go")      settings.sounds = false silences them
--
-- The sounds:
--   count, go                         the countdown: 3, 2, 1, GO!
--   checkpoint                        a checkpoint (no record to compare with yet)
--   checkpoint_ahead / _behind        a checkpoint, ahead of / behind your record split
--   lap, final_lap                    circuits: a lap done / the last lap begins
--   finish, record                    the finish / a new record
--   fail                              DNF
--   cp_add, cp_undo, save, error      the creator

local DIR = "lib/racing/sounds/"

return function(settings: any, log: (string) -> ())
    local Sound = {}
    local warned = false

    function Sound.play(name: string)
        if settings.sounds == false then
            return
        end
        local a = (vise :: any).audio
        if type(a) ~= "table" or type(a.play) ~= "function" then
            if not warned then
                warned = true
                log("sounds: this VISE has no vise.audio; the races are silent")
            end
            return
        end
        local ok, played = pcall(a.play, DIR .. name .. ".wav")
        if (not ok or played == false) and not warned then
            warned = true -- (once: a missing file would say it every checkpoint)
            log("sounds: could not play " .. name .. ".wav (" .. tostring(played) .. ")")
        end
    end

    return Sound
end
