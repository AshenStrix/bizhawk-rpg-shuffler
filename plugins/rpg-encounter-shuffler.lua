local plugin = {}

plugin.name = "RPG Encounter Shuffler"
plugin.author = "authorblues and kalimag (MMDS), Phiggle, Rogue_Millipede, Shadow Hog, expeditedDelivery, Smight, endrift, ZoSym, Extreme0, L Thammy (Chaos Damage Shuffler), AshenStrix (RPG Shuffler)"
plugin.minversion = "2.6.3"
plugin.settings =
{
	{ name='SuppressLog', type='boolean', label='Suppress "ROM unrecognized"/"on Level 1" logs'},
	{ name='DebugSingleGame', type='boolean', label='Debugging: Rearm the shuffler logic even if no new game was loaded' },
	{ name='grace', type='number', label="Minimum grace period before swapping (won't go < 10 frames)", default=10 },
	{ name='BaseSwapChance', type='number', label="Percent chance, increasing linearly, of an encounter triggering a swap", default=100},
	{ name='SwapChanceIncrease', type='boolean', label="Increase chance with every suppressed swap", default=true},
	{ name='SwapChanceIncreaseAmount', type='number', label="Percent to increment swap chance with each encounter", default=5},
	{ name='WriteSwapChanceToFile', type='boolean', label="Write current swap chance to a file for display", default=false},
	{ name='SubtractFromRemainingSwaps', type='boolean', label="Subtract remaining swaps from file for display", default=false},
}

plugin.description =
[[
	This is the prototype of an offshoot of the Damage Shuffler, made to allow for adding RPGs to the logic.
	Right now it only supports swapping on hitting a random encounter, but more logic is planned.
	Currently supports arbitrary versions of Final Fantasy 1-9, will add many more games as time goes on.
]]

local NO_MATCH = 'NONE'

-- debugging settings
local PAUSE_ON_SWAP = false -- pause whenever a swap is scheduled
local PAUSE_AFTER_DELAY = false -- pause when a swap would occur after the frame delay

local tags = {}
local tag
local gamemeta
local prevdata
local debug_timer
local swap_scheduled
local shouldSwap
local prev_framecount
local swap_chance
local swaps_remaining


--returns true if the die roll determines we should still swap if the swap requirements are met, then increases the chance if it fails
--if it succeeds, resets the swap chance
local function checkRandomSwap(settings)
	if settings.BaseSwapChance ~= 100 and swap_chance < 100 then
		if math.random(100) >= swap_chance then 
			swap_chance = settings.SwapChanceIncrease and (swap_chance + settings.SwapChanceIncreaseAmount) or swap_chance
			if settings.WriteSwapChanceToFile then
				write_data('output-info/swap-chance.txt', swap_chance)
			end
			return false
			-- don't swap
		end
	end
	swap_chance = settings.BaseSwapChance
	if settings.WriteSwapChanceToFile then
		write_data('output-info/swap-chance.txt', swap_chance)
	end
	return true
end

-- update value in prevdata and return whether the value has changed, new value, and old value
-- value is only considered changed if it wasn't nil before
local function update_prev(key, value)
	if key == nil or value == nil then
		error("update_prev requires both a key and a value")
	end
	local prev_value = prevdata[key]
	prevdata[key] = value
	local changed = prev_value ~= nil and value ~= prev_value
	return changed, value, prev_value
end

local function encounter_swap(gamemeta)
	return function()
		local encounterChanged, curInEncounter = update_prev('encounterStatus', gamemeta.inEncounter())
		local allowSwap = gamemeta.allow_swap()
		--gamemeta.logfunc()
		return (encounterChanged and curInEncounter and allowSwap), (gamemeta.frameDelay and gamemeta.frameDelay())
	end
end

local function ff2nes_swap(gamemeta)
	return function()
		local isChanged, curValue, prevValue = update_prev('ff2Transition', gamemeta.transitionCounter())
		return isChanged and (curValue == 0x0041) and (prevValue == 0x0040)
	end
end

local function lufia2snes_swap(gamemeta)
	return function()
		local encounterChanged, curTurnValue = update_prev('encounterStatus', gamemeta.encounter_memory())
		local dummy, curLoadValue = update_prev('startup_status', gamemeta.startup_memory())
		local curInEncounter = false
		--log_console(curValue)
		if curTurnValue == 0x00FF and encounterChanged and curLoadValue ~= 0x00FF then
			memory.write_u8(0x11e8, 00, "WRAM")
			curInEncounter = true
		elseif curTurnValue == 01 and curLoadValue ~= 0x00FF then
			curInEncounter = true
		end
		return (encounterChanged and curInEncounter), (gamemeta.frameDelay and gamemeta.frameDelay())
	end
end

local gamedata = {
	['Lufia2_SNES']={ -- Lufia 2 SNES
		func=lufia2snes_swap,
		encounter_memory=function() return memory.read_u8(0x11e8, "WRAM") end,
		startup_memory=function() return memory.read_u8(0x0071, "WRAM") end,
	},
	['FF1_NES']={ -- Final Fantasy 1 NES
		func=encounter_swap,
		inEncounter=function() return memory.read_u8(0x0081, "RAM") == 0x068 end, --TODO: Find earlier swap
		allow_swap=function() return true end,
	},
	['FF2_NES']={ -- Final Fantasy 2 NES
		func=ff2nes_swap,
		transitionCounter=function() return memory.read_u8(0x008C, "RAM") end, --TODO: Test small delay, probably fine though
	},
	['FF1_2_GBA']={ -- Final Fantasy 1 & 2: Dawn of Souls GBA
		func=encounter_swap,
		inEncounter=function() return memory.read_u8(0x0000, "EWRAM") == 0x0001 end, --TODO:
		allow_swap=function() return memory.read_u32_le(0x2384, "EWRAM") ~= 0x01010101 end,
		logfunc=function() log_console(memory.read_u32_le(0x2384, "EWRAM")) end,
		frameDelay=function() return memory.read_u8(0x2388, "EWRAM") == 0x00FF and 3 or 80 end,
	},	
	['FF3_NES']={ -- Final Fantasy 3 NES
		func=encounter_swap,
		inEncounter=function() return memory.read_u8(0x0001, "RAM") == 0x0001 end, --TODO:Fix Swap when starting credits sequence, find earlier swap point while at it (maybe, probably fine)
		allow_swap=function() return true end,
	},
	['FF4_SNES']={ -- Final Fantasy 4 SNES
		func=encounter_swap,
		inEncounter=function() return memory.read_u16_le(0x000684, "WRAM") == 0x0100 end, --TODO:
		allow_swap=function() return true end,
		frameDelay=function() return 80 end,
	},
	['FF5_GBA']={ -- Final Fantasy 5 GBA
		func=encounter_swap,
		inEncounter=function() return memory.read_u8(0x96E0, "EWRAM") == 0x0011 end, --TODO: Try transition from 0x0011 -> 0x000A
		allow_swap=function() return true end,
		frameDelay=function() return 80 end,
	},
	['FF6_SNES']={ -- Final Fantasy 6 SNES
		func=encounter_swap,
		inEncounter=function() return memory.read_u16_le(0x000054, "WRAM") == 0xFF00 end,
		allow_swap=function() return true end,
	},
	['ChronoTrigger_SNES']={ -- Chrono Trigger SNES
		func=encounter_swap,
		inEncounter=function() return memory.read_u8(0x001A9E, "WRAM") == 0xFF end,
		allow_swap=function() return true end,
	},
	['FF7_PSX']={ -- Final Fantasy 7 PSX
		func=encounter_swap,
		inEncounter=function() return memory.read_u8(0x062FF9, "MainRAM") == 0x001 end,
		allow_swap=function() return true end,
		frameDelay=function() return 200 end,
	},
	['FF8_PSX']={ -- Final Fantasy 8 PSX
		func=encounter_swap,
		inEncounter=function() return memory.read_u16_le(0x0DD6CC, "MainRAM") == 0x3021 end,
		allow_swap=function() return true end,
		frameDelay=function() return 150 end,
	},
	['FF9_PSX']={ -- Final Fantasy 9 PSX
		func=encounter_swap,
		inEncounter=function() return memory.read_u16_le(0x0BD990, "MainRAM") == 0x102B end,
		allow_swap=function() return true end,
		frameDelay=function() return 250 end,
	},
	['Quest64_N64']={ -- Quest 64 N64
		func=encounter_swap,
		inEncounter=function() return memory.read_u16_be(0x08C592, "RDRAM") == 0x0205 end,
		allow_swap=function() return true end,
	},
}

local backupchecks = {
	['FF7_PSX']={ --FF7_PSX (Final Fantasy VII.xml using BizHawk's CD Bundler)
		logfunc= function() return gameinfo.getromname() end,
		test=function() return gameinfo.getromname() == 'Final Fantasy VII'	end,
		tag='FF7_PSX'
	},
	['FF8_PSX']={ --FF8_PSX (Final Fantasy VIII.xml using BizHawk's CD Bundler)
		logfunc= function() return gameinfo.getromname() end,
		test=function() return gameinfo.getromname() == 'Final Fantasy VIII' end,
		tag='FF8_PSX'
	},
	['FF9_PSX']={ --FF9_PSX (Final Fantasy IX.xml using BizHawk's CD Bundler)
		logfunc= function() return gameinfo.getromname() end,
		test=function() return gameinfo.getromname() == 'Final Fantasy IX' end,
		tag='FF9_PSX'
	},
}

function read_data(filename, mode)
	local handle, err = io.open(filename, mode or 'r')
	if handle == nil then
		log_message(string.format("Couldn't read from file: %s", filename))
		log_message(err)
		return
	end
	swaps_remaining = handle:read()
	handle:close()
end

local function get_game_tag()
	-- try to just match the rom hash first
	local tag = get_tag_from_hash_db(gameinfo.getromhash(), 'plugins/encounter-shuffler-hashes.dat')
	if tag ~= nil and gamedata[tag] ~= nil then
		return tag
	end

	-- check to see if any of the rom name samples match
	local name = gameinfo.getromname()
	log_console(name)
	for _,check in pairs(backupchecks) do
		check.logfunc()
		if check.test() then
			log_console("got through the check")
			return check.tag
		end
	end

	return nil
end

local function handle_PS2_game()
	if gameinfo.getromhash then --if game is in the PS2 game list
			--send swap to controller
			client.pause()
			return true
	end
	return nil
end

function plugin.on_game_load(data, settings)
	prevdata = {}
	debug_timer = 0
	swap_scheduled = false
	shouldSwap = function() return false end

	prev_framecount = emu.framecount()

	tag = tags[gameinfo.getromhash()] or get_game_tag()
	tags[gameinfo.getromhash()] = tag or NO_MATCH

	-- ONLY APPLY THESE TO RECOGNIZED GAMES
	-- ONLY APPLY THESE TO RECOGNIZED GAMES
	-- ONLY APPLY THESE TO RECOGNIZED GAMES

	-- TODO: set min and max level variable by game

	-- first time through with a bad match, tag will be nil
	-- can use this to print a debug message only the first time

	if tag ~= nil and tag ~= NO_MATCH then
		gamemeta = gamedata[tag]
		local func = gamemeta.func
		shouldSwap = func(gamemeta)
		swap_chance = settings.BaseSwapChance
		math.randomseed(os.time())
	else
		gamemeta = nil
	end

	-- log stuff
	if tag ~= nil then 
		log_console('Encounter Shuffler: recognized as ' .. string.format(tag))
	elseif tag == nil or tag == NO_MATCH then
		if handle_PS2_game() then
			return
		end
		if settings.SuppressLog ~= true then
			log_console(string.format('Encounter Shuffler: unrecognized - do you have encounter-shuffler-hashes.dat? %s (%s)',
			gameinfo.getromname(), gameinfo.getromhash())) end
	end
end

local function subtract_swap()
	read_data('output-info/remaining-swaps.txt')
	log_console("Read Data: ", swaps_remaining)
	write_data('output-info/remaining-swaps.txt', swaps_remaining - 1)
end

function plugin.on_frame(data, settings)
	-- Detect resets, savestate load or rewind (or turbo if "Run lua scripts when turboing" is disabled)
	local inputs = joypad.get()
	local new_framecount = emu.framecount()
	if inputs.Reset or inputs.Power or new_framecount ~= prev_framecount + 1 then
		prevdata = {} -- reset prevdata to avoid swaps
	end
	prev_framecount = new_framecount

	-- TODO: CAN WE MAKE THIS A FUNCTION AND CALL IT WHEN WE NEED IT

	-- avoiding super short swaps (<10) as a precaution
	local grace = math.max(gamemeta and gamemeta.grace or 0, settings.grace, 10)

	if settings.DebugSingleGame and swap_scheduled then
		debug_timer = debug_timer + 1
		-- rearm the shuffler even though no on_load happened to reset things
		if debug_timer > grace then
			prevdata = {}
			debug_timer = 0
			swap_scheduled = false
		end
	end

	-- run the check method for each individual game

	if not swap_scheduled then

		-- PROCESS "DON'T SWAP" SETTINGS HERE
		-- A function like this should be generalizable for other games in the future to make exceptions 
		-- so that users can turn off specific swap conditions
		-- laid out by a DisableExtraSwaps function

		-- If we have a non-bizhawk game
			--client.pause()
			--send swap signal to controller (create file?)

		-- AND NOW WE SWAP
		local schedule_swap, delay = shouldSwap(prevdata)
		if schedule_swap and frames_since_restart > grace and checkRandomSwap(settings) then
			delay = delay or 3
			debug_timer = -delay
			swap_game_delay(delay)
			swap_scheduled = true
			if settings.SubtractFromRemainingSwaps then	subtract_swap() end
			if not settings.SuppressLog or settings.DebugSingleGame then
				log_console('Encounter Shuffler: swap scheduled for %s (frame: %d, delay: %d)', tag, frames_since_restart, delay)
			end
			if PAUSE_ON_SWAP then client.pause() end
			if PAUSE_AFTER_DELAY then next_pause_time = config.frame_count + delay end
		end
	end
	if PAUSE_AFTER_DELAY then
		 if next_pause_time and (config.frame_count >= next_pause_time) then
			 client.pause()
			 next_pause_time = nil
		 end
	end
end

return plugin