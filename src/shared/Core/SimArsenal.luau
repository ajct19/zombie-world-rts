--!native
-- The Arsenal (2026-10-04): units such as Artillery and special nukes, each earned with the
-- in-game currency or bought with Robux. A mixin of the flattened Sim class, after
-- SimNukes. What a player may use is a bit mask per owner (Sim.o_unlock, Defs.UNLOCK; the match's host
-- sets it from the player's saved unlocks with Sim.set_unlocks): without the bit the Sim refuses the
-- build, the launch or the call. The AI builds none of it.
--
--   Artillery (structure)  shells whatever isn't its owner's or an ally's within range, on its own
--   Airfield (structure)   flies an air strike at a tile within range, then rearms
--   Railgun (structure)    fires a slug at any tile on the map, then reloads
--   Mega Nuke (silo)       an atom bomb with twice the radii
--   Scattershot (silo)     an atom bomb's crater, and 4 to 6 warheads around it
--   Reinforcements (call)  gold for a fifth of the troop cap
--   Rapid Reload           every reload of its owner's takes half as long
--
-- Shells, air strikes and slugs are munitions like the bombs (SimNukes: the same list, the same NUKE /
-- BOOM events, a straight flight path), but they land as a strike (_strike): they take no land and
-- leave no fallout. A strike kills a share of each army with land under it and damages the structures
-- there, never its owner's or an ally's. Structures have health only for this (Rules.STRUCT_HP): at 0
-- one loses a level and is whole again, or is destroyed at level 1.

local Defs = require("./Defs")
local Ev = require("./Ev")
local Rules = require("./Rules")
local SimState = require("./SimState")

local readi32 = buffer.readi32
local readu8 = buffer.readu8

local filled = SimState.filled
local a_an = SimState.a_an
local MAXO = Defs.MAX_OWNERS
local STRUCT_KINDS = SimState.STRUCT_KINDS

local S_SAM = Defs.S_SAM
local S_SILO = Defs.S_SILO
local S_ARTILLERY = Defs.S_ARTILLERY
local U_TRANSPORT = Defs.U_TRANSPORT
local N_WARHEAD = Defs.N_WARHEAD
local N_SCATTER = Defs.N_SCATTER
local N_SHELL = Defs.N_SHELL
local N_AIRSTRIKE = Defs.N_AIRSTRIKE
local N_SLUG = Defs.N_SLUG
local UNLOCK = Defs.UNLOCK

local SimArsenal = {}

--- What a locked build / launch / call tells the player (the client offers the unlock itself).
SimArsenal.LOCKED_TEXT = "Unlock %s in the Arsenal first"

function SimArsenal.install(C)
	function C:_init_arsenal()
		--- Defs.UNLOCK bits per owner.
		self.o_unlock = filled(MAXO, 0)
		--- Tick of each owner's last Reinforcements call.
		self.o_reinforce_tick = filled(MAXO, -100000)
		--- Finished batteries, in the order they finished.
		self.batteries = {} :: { any }
	end

	--- The Arsenal unlocks `id` plays with (a Defs.UNLOCK bit mask), from now on.
	function C:set_unlocks(id: number, mask: number)
		if id > 0 and id < MAXO and type(mask) == "number" and mask == mask then
			self.o_unlock[id] = bit32.band(math.max(0, math.floor(mask)), Defs.UNLOCK_ALL)
		end
	end

	function C:has_unlock(id: number, bit: number): boolean
		return bit == 0 or bit32.band(self.o_unlock[id] or 0, bit) ~= 0
	end

	--- Neither `a`'s own nor an ally's: what a strike may hurt.
	function C:_strike_enemy(a: number, b: number): boolean
		return b > 0 and b ~= a and not self:allied(a, b)
	end

	--- The tick to record for a shot `s` fires now (its `shots` queue: a shot reloads until that tick
	--- + Rules.RELOAD_TICKS). With Rapid Reload the shot is recorded as fired earlier, so everything
	--- that reads the queue (the Sim, the mirror's reload bar) needs only the kind's own reload time.
	function C:shot_stamp(s: any): number
		local tick = self.tick
		if bit32.band(self.o_unlock[s.owner] or 0, UNLOCK.reload2x) == 0 then
			return tick
		end
		local base = Rules.RELOAD_TICKS[s.kind] or 0
		return tick - (base - math.max(1, math.ceil(base * Rules.RAPID_RELOAD_MULT)))
	end

	-- =========================================================================================
	-- Structure health
	-- =========================================================================================

	--- `dmg` to structure `s` from owner `by`: at 0 health it loses a level (and is whole again) or,
	--- at level 1, is destroyed.
	function C:damage_struct(s: any, dmg: number, by: number)
		if s.dead or dmg <= 0 then
			return
		end
		local full = Rules.STRUCT_HP[s.kind] or 1000
		s.hp = (s.hp or full) - dmg
		if s.hp > 0 then
			return
		end
		local owner = s.owner
		local title = Defs.STRUCT_TITLES[s.kind]
		if s.level <= 1 then
			self:destroy_struct(s)
			self:msg(owner, Defs.MSG_BAD, string.format("%s destroyed your %s", self:name_of(by), title))
			return
		end
		s.level -= 1
		s.hp = full
		local b = owner * STRUCT_KINDS + s.kind
		self.o_slevel[b] -= 1
		if s.active then
			self.o_alevel[b] -= 1
		end
		self:ev({ Ev.STRUCT_LEVEL, s.sid, s.level, s.active_tick })
		-- a SAM or silo loses a missile slot: one still reloading goes first
		if s.kind == S_SAM or s.kind == S_SILO or s.kind == Defs.S_ANTIDOTE then
			if #s.shots > s.level then
				while #s.shots > s.level do
					table.remove(s.shots)
				end
				self:ev({ Ev.STRUCT_SHOTS, s.sid, table.clone(s.shots) })
			end
		end
		self:msg(
			owner,
			Defs.MSG_BAD,
			string.format("%s knocked your %s down to level %d", self:name_of(by), title, s.level)
		)
	end

	-- =========================================================================================
	-- Artillery
	-- =========================================================================================

	--- A finished battery starts its first gap (SimStructures._activate).
	function C:_battery_ready(s: any)
		s.next_fire = self.tick + self:_battery_gap(s)
		table.insert(self.batteries, s)
	end

	function C:_battery_gap(s: any): number
		local gap = self.rng:randi_range(Rules.ARTILLERY_GAP_MIN, Rules.ARTILLERY_GAP_MAX)
		if bit32.band(self.o_unlock[s.owner] or 0, UNLOCK.reload2x) ~= 0 then
			gap = math.max(1, math.ceil(gap * Rules.RAPID_RELOAD_MULT))
		end
		return gap
	end

	--- Where battery `s` aims: the nearest structure in range that isn't its owner's or an ally's,
	--- else enemy land found by a few random looks over its range. -1: nothing.
	function C:_battery_target(s: any): number
		local R = self.R
		local id = s.owner
		local range = R.artillery_range()
		local r2 = range * range
		local range_d2 = self.range_d2
		local best = -1
		local bd = 0.0
		for _, st in self:structs_in_box(s.tile, self.geo_span(s.tile, range), math.ceil(range)) do
			if st.dead or not self:_strike_enemy(id, st.owner) then
				continue
			end
			local d = range_d2(s.tile, st.tile)
			if d <= r2 and (best < 0 or d < bd or (d == bd and st.tile < best)) then
				best = st.tile
				bd = d
			end
		end
		if best >= 0 then
			return best
		end
		local W, H = self.W, self.H
		local cx, cy = s.tile % W, s.tile // W
		local owner = self.owner
		local land = self.land
		local rng = self.rng
		for _ = 1, Rules.ARTILLERY_SAMPLES do
			local ang = rng:randf() * 2.0 * math.pi
			local rad = range * math.sqrt(rng:randf())
			local x = math.floor(cx + math.cos(ang) * rad + 0.5)
			local y = math.floor(cy + math.sin(ang) * rad + 0.5)
			if x < 0 or y < 0 or x >= W or y >= H then
				continue
			end
			local t = y * W + x
			if readu8(land, t) == 1 and self:_strike_enemy(id, readi32(owner, t * 4)) then
				return t
			end
		end
		return -1
	end

	--- Batteries whose gap is over fire a shell (or look again in a moment).
	function C:arsenal_tick()
		local list = self.batteries
		local n = #list
		if n == 0 then
			return
		end
		local tick = self.tick
		local R = self.R
		local w = 0
		for i = 1, n do
			local s = list[i]
			if s.dead then
				continue
			end
			w += 1
			list[w] = s
			if tick < s.next_fire then
				continue
			end
			local t = self:_battery_target(s)
			if t < 0 then
				s.next_fire = tick + Rules.ARTILLERY_IDLE_TICKS
				continue
			end
			s.next_fire = tick + self:_battery_gap(s)
			local arc = R.munition_arc(self.W, self.H, s.tile, t, N_SHELL)
			self:_spawn_nuke(N_SHELL, s.owner, s.tile, t, R.nuke_arc_ticks(arc, N_SHELL), arc)
		end
		for i = n, w + 1, -1 do
			list[i] = nil
		end
	end

	-- =========================================================================================
	-- Strikes (a shell, an air strike or a slug lands)
	-- =========================================================================================

	function C:_strike(n: any)
		local kind = n.kind
		if kind == Defs.N_ANTIDOTE then
			self:_antidote_strike(n)
			return
		end
		local to = n.to_tile
		local shooter = n.owner
		local R = self.R
		local range_d2 = self.range_d2
		local _, radius = R.nuke_radii(kind)
		local r2 = radius * radius
		local owner = self.owner
		-- land under the blast, per army that isn't the shooter's or an ally's (a shell: the tile it hits)
		local hit: { [number]: number } = {}
		local order = {}
		if kind == N_SHELL then
			local o = readi32(owner, to * 4)
			if self:_strike_enemy(shooter, o) then
				hit[o] = 1
				table.insert(order, o)
			end
		else
			for _, t in self:disk_tiles(to, radius, true) do
				local o = readi32(owner, t * 4)
				if self:_strike_enemy(shooter, o) then
					if hit[o] == nil then
						hit[o] = 0
						table.insert(order, o)
					end
					hit[o] += 1
				end
			end
		end
		local o_troops = self.o_troops
		local dbg_flow = self.dbg_flow
		local tick = self.tick
		for _, o in order do
			local troops = o_troops[o]
			local kill = Rules.strike_kill(kind, troops, hit[o] * R.K_AREA)
			if kill <= 0 then
				continue
			end
			local keep = 1.0 - kill / math.max(troops, 1.0)
			dbg_flow[o * 5 + 3] += kill
			o_troops[o] = troops - kill
			if kind ~= N_SHELL then
				-- the same share of its armies in the field and at sea
				for _, a in self.attacks do
					if not a.dead and a.attacker == o then
						a.troops *= keep
					end
				end
				for _, u in self.unit_list do
					if not u.dead and u.owner == o and u.kind == U_TRANSPORT then
						u.troops *= keep
					end
				end
				self:add_grudge(o, shooter, Rules.HOSTILE_TICKS)
				self.o_attacked_tick[o] = tick
			end
		end
		local dmg = Rules.STRIKE_DAMAGE[kind] or 0
		if dmg > 0 then
			local r = math.max(1, math.ceil(radius))
			for _, s in self:structs_in_box(to, math.max(1, self.geo_span(to, radius)), r) do
				if not s.dead and self:_strike_enemy(shooter, s.owner) and range_d2(to, s.tile) <= r2 then
					self:damage_struct(s, dmg, shooter)
				end
			end
		end
		self:ev({ Ev.BOOM, n.uid, kind, to, math.max(1, math.ceil(radius)), shooter })
		local victim = readi32(owner, to * 4)
		if kind ~= N_SHELL and self:_strike_enemy(shooter, victim) then
			self:msg(
				victim,
				Defs.MSG_BAD,
				string.format(
					"%s from %s hit your land",
					SimState.cap_first(a_an(Defs.NUKE_TITLES[kind])),
					self.o_name[shooter]
				)
			)
		end
	end

	-- =========================================================================================
	-- Scattershot
	-- =========================================================================================

	--- The warheads that leave the silo with a scattershot aimed at `aim`: Rules.SCATTER_MIN..MAX of
	--- them, evenly around the aim point (a random turn, a little jitter), SCATTER_NEAR..FAR tiles out,
	--- never onto `id`'s or an ally's land. Each lands a moment after the last.
	function C:_scatter_warheads(id: number, from_tile: number, aim: number, flight: number)
		local R = self.R
		local rng = self.rng
		local W, H = self.W, self.H
		local ax, ay = aim % W, aim // W
		local owner = self.owner
		local count = rng:randi_range(Rules.SCATTER_MIN, Rules.SCATTER_MAX)
		local base = rng:randf() * 2.0 * math.pi
		local near, far = Rules.SCATTER_NEAR_FULL / R.K_LIN, Rules.SCATTER_FAR_FULL / R.K_LIN
		local fired = 0
		for i = 0, count - 1 do
			local t = -1
			for _ = 1, 6 do
				local ang = base + i * 2.0 * math.pi / count + rng:randf_range(-0.3, 0.3)
				local rad = rng:randf_range(near, far)
				local x = math.floor(ax + math.cos(ang) * rad + 0.5)
				local y = math.floor(ay + math.sin(ang) * rad + 0.5)
				if x < 0 or y < 0 or x >= W or y >= H then
					continue
				end
				local c = y * W + x
				local o = readi32(owner, c * 4)
				if o == id or (o ~= 0 and self:allied(id, o)) then
					continue
				end
				t = c
				break
			end
			if t < 0 then
				continue
			end
			fired += 1
			local arc = R.nuke_arc(W, H, from_tile, t)
			local wn = self:_spawn_nuke(
				N_WARHEAD,
				id,
				from_tile,
				t,
				math.max(flight, R.nuke_arc_ticks(arc, N_SCATTER)) + fired * 2,
				arc
			)
			wn.target_owner = readi32(owner, t * 4)
		end
	end

	-- =========================================================================================
	-- Reinforcements
	-- =========================================================================================

	--- Ticks until `id` may call Reinforcements again (0: now).
	function C:reinforce_wait(id: number): number
		return math.max(0, self.o_reinforce_tick[id] + Rules.REINFORCE_COOLDOWN_TICKS - self.tick)
	end

	--- Reinforcements intent: Rules.REINFORCE_COST gold for a fifth of the troop cap, never past it.
	function C:reinforce(id: number): boolean
		local is_vax = self.game_mode == "zombie" and not self:is_infected(id)
		if not is_vax and not self:has_unlock(id, UNLOCK.reinforce) then
			self:msg(id, Defs.MSG_INFO, string.format(SimArsenal.LOCKED_TEXT, "Reinforcements"))
			return false
		end
		local wait = self:reinforce_wait(id)
		if wait > 0 then
			self:msg(
				id,
				Defs.MSG_INFO,
				string.format("Reinforcements are ready in %d s", math.ceil(wait / Rules.TICK_RATE))
			)
			return false
		end
		local troops = Rules.reinforce_troops(self.o_troops[id], self.o_cap[id])
		if not is_vax and troops <= 0 then
			self:msg(id, Defs.MSG_INFO, "Your army is already at its cap")
			return false
		end
		local cost = if is_vax then 0 else Rules.REINFORCE_COST
		if cost > 0 and self.o_gold[id] < cost then
			self:msg(id, Defs.MSG_INFO, "Not enough gold for Reinforcements")
			return false
		end
		if cost > 0 then
			self.o_gold[id] -= cost
		end
		local gain = math.max(troops, 0)
		if gain > 0 then
			self.o_troops[id] += gain
		end
		self.o_reinforce_tick[id] = self.tick
		if is_vax then
			self.o_immune_until[id] = self.tick + Rules.VACCINE_DURATION_TICKS
			if self._d_bio_fx ~= nil and self.o_spawn_tile[id] >= 0 then
				table.insert(self._d_bio_fx, { "vaccine", self.o_spawn_tile[id], id, 0 })
			end
		end
		self:ev({ Ev.REINFORCE, id, gain, self.tick + Rules.REINFORCE_COOLDOWN_TICKS, if is_vax then self.o_immune_until[id] else 0 })
		self._force_stats = true
		return true
	end

	--- Zombie Plague (Patient Zero / Infected role): drop spores on any contestable land tile to open a new beachhead.
	function C:spore_drop(id: number, tile: number): boolean
		if self.game_mode ~= "zombie" or not self:is_infected(id) then
			return false
		end
		local cd = Rules.SPORE_DROP_COOLDOWN_TICKS
		local wait = math.max(0, self.o_reinforce_tick[id] + cd - self.tick)
		if wait > 0 then
			self:msg(
				id,
				Defs.MSG_INFO,
				string.format("Spore Drop is ready in %d s", math.ceil(wait / Rules.TICK_RATE))
			)
			return false
		end
		if tile < 0 or tile >= self.N or not self:claimable(tile) then
			self:msg(id, Defs.MSG_INFO, "Drop spores on land")
			return false
		end
		local owner = self.owner
		local cur = readi32(owner, tile * 4)
		if cur == id or (cur ~= 0 and self:is_infected(cur)) then
			self:msg(id, Defs.MSG_INFO, "Pick enemy or neutral land for Spore Drop")
			return false
		end
		local r = math.max(5.0, (Rules.SPORE_DROP_RADIUS or 10) / self.R.K_LIN)
		local r2 = r * r
		local W, H = self.W, self.H
		local cx = tile % W
		local cy = (tile - cx) // W
		local ri = math.ceil(r)
		local claimed = 0
		for dy = -ri, ri do
			local y = cy + dy
			if y < 0 or y >= H then
				continue
			end
			for dx = -ri, ri do
				local x = cx + dx
				if x < 0 or x >= W then
					continue
				end
				if dx * dx + dy * dy <= r2 then
					local t = y * W + x
					if self:claimable(t) then
						local o = readi32(owner, t * 4)
						if o == 0 or not self:is_infected(o) then
							self:set_owner(t, id)
							claimed += 1
						end
					end
				end
			end
		end
		if claimed == 0 then
			return false
		end
		self.o_troops[id] = math.min(
			self.o_troops[id] + (Rules.SPORE_DROP_TROOPS or 15000),
			self.o_cap[id] * Rules.ZOMBIE_OVERCAP_MULT
		)
		self.o_reinforce_tick[id] = self.tick
		self:ev({ Ev.REINFORCE, id, Rules.SPORE_DROP_TROOPS or 15000, self.tick + cd, 0 })
		if self._d_bio_fx ~= nil then
			table.insert(self._d_bio_fx, { "spore_drop", tile, id, claimed })
		end
		self._force_stats = true
		return true
	end

	--- Zombie Plague (Survivor role): physical Antidote sortie lands from an Antidote Center (S_ANTIDOTE).
	--- Purges infected tiles in radius, cuts hit Horde troops (-35%), freezes/suppresses Bio-Hives for 25s,
	--- deals 1 HP to Bio-Hives (destroying a Hive collapses troops + pays gold WITHOUT adding Global Cure),
	--- and grants local 15s Bio-Shield to caster & Coalition teammates in the drop zone.
	function C:_antidote_strike(n: any)
		local id = n.owner
		local tile = n.to_tile
		local R = self.R
		local _, radius = R.nuke_radii(Defs.N_ANTIDOTE)
		self:ev({ Ev.BOOM, n.uid, Defs.N_ANTIDOTE, tile, math.max(1, math.ceil(radius)), id })
		if self.game_mode ~= "zombie" or self.phase ~= Defs.PHASE_PLAYING then
			return
		end
		local shield_until = self.tick + (Rules.VACCINE_DURATION_TICKS or 150)
		if id > 0 and id <= self.owner_total and self.o_alive[id] == 1 and not self:is_infected(id) then
			self.o_immune_until[id] = math.max(self.o_immune_until[id] or 0, shield_until)
			self:ev({ Ev.REINFORCE, id, 0, self.o_reinforce_tick[id] or 0, self.o_immune_until[id] })
		end
		local owner = self.owner
		local r = math.max(5.0, (Rules.ANTIDOTE_DROP_RADIUS or 14) / R.K_LIN)
		local r2 = r * r
		local hr = math.max(r, (Rules.ANTIDOTE_HIVE_HIT_RADIUS or 20) / R.K_LIN)
		local hr2 = hr * hr
		local W, H = self.W, self.H
		local cx = tile % W
		local cy = (tile - cx) // W
		local ri = math.ceil(r)
		local hit_inf: { [number]: boolean } = {}
		local hive_hit: { [number]: boolean } = {}
		local hive_killed: { [number]: boolean } = {}
		local shielded_allies: { [number]: boolean } = {}
		local max_hp = Rules.HIVE_MAX_HP or 3
		local core_r = self:hive_core_radius()
		local core_r2 = core_r * core_r
		local range_d2 = self.range_d2
		-- Pre-check which Bio-Hives are in hit radius and whether this drop reduces them to 0 HP,
		-- so surviving/frozen Hives keep their 6-tile green Bio-Core intact directly under ☣/❄.
		for zid = 1, self.owner_total do
			if self.o_alive[zid] == 1 and self:is_infected(zid) then
				local ht = self.o_hive_tile[zid]
				if ht >= 0 then
					local hx = ht % W
					local hy = (ht - hx) // W
					local dx = hx - cx
					local dy = hy - cy
					if dx * dx + dy * dy <= hr2 then
						hit_inf[zid] = true
						hive_hit[zid] = true
						local z_max = if self.o_hive_max_hp ~= nil and (self.o_hive_max_hp[zid] or 0) > 0
							then self.o_hive_max_hp[zid]
							else max_hp
						local cur_hp = self.o_hive_hp[zid]
						if cur_hp == nil or cur_hp <= 0 then
							cur_hp = z_max
						end
						if cur_hp - 1 <= 0 then
							hive_killed[zid] = true
						end
					end
				end
			end
		end
		local purged = 0
		for dy = -ri, ri do
			local y = cy + dy
			if y < 0 or y >= H then
				continue
			end
			for dx = -ri, ri do
				local x = cx + dx
				if x < 0 or x >= W then
					continue
				end
				if dx * dx + dy * dy <= r2 then
					local t = y * W + x
					if self:claimable(t) then
						local o = readi32(owner, t * 4)
						if o > 0 and self:is_infected(o) then
							hit_inf[o] = true
							local ht = self.o_hive_tile[o]
							if ht == t then
								hive_hit[o] = true
							elseif ht >= 0 and not hive_killed[o] and range_d2(t, ht) <= core_r2 then
								-- Surviving/frozen Bio-Hive keeps its green core anchored directly beneath ☣/❄.
								continue
							else
								local nw = 0
								if id > 0 and self.o_alive[id] == 1 and SimState.touches(self, t, id) then
									nw = id
								end
								self:set_owner(t, nw)
								purged += 1
							end
						elseif o > 0 and o ~= id and not self:is_infected(o) and self:allied(id, o) then
							shielded_allies[o] = true
						end
					end
				end
			end
		end
		for ally_id in shielded_allies do
			if self.o_alive[ally_id] == 1 then
				self.o_immune_until[ally_id] = math.max(self.o_immune_until[ally_id] or 0, shield_until)
				self:ev({ Ev.REINFORCE, ally_id, 0, self.o_reinforce_tick[ally_id] or 0, self.o_immune_until[ally_id] })
			end
		end
		local hit_order = {}
		for zid in hit_inf do
			table.insert(hit_order, zid)
		end
		table.sort(hit_order)
		local dmg_keep = 1.0 - (Rules.ANTIDOTE_TROOP_DAMAGE_SHARE or 0.35)
		local boss_dmg_keep = 1.0 - (Rules.BOSS_ANTIDOTE_TROOP_DAMAGE_SHARE or 0.22)
		local freeze_ticks = Rules.ANTIDOTE_FREEZE_TICKS or 250
		local boss_freeze_ticks = Rules.BOSS_ANTIDOTE_FREEZE_TICKS or 120
		local boss_hp = Rules.BOSS_HIVE_MAX_HP or 5
		for _, zid in hit_order do
			if self.phase ~= Defs.PHASE_PLAYING then
				break
			end
			if self.o_alive[zid] == 0 then
				continue
			end
			local z_max = if self.o_hive_max_hp ~= nil and (self.o_hive_max_hp[zid] or 0) > 0
				then self.o_hive_max_hp[zid]
				else max_hp
			local is_boss = z_max >= boss_hp
			local z_keep = if is_boss then boss_dmg_keep else dmg_keep
			local z_freeze = if is_boss then boss_freeze_ticks else freeze_ticks
			self.o_troops[zid] = math.floor(self.o_troops[zid] * z_keep)
			for _, a in self.attacks do
				if not a.dead and a.attacker == zid then
					a.troops = math.floor(a.troops * z_keep)
				end
			end
			for _, u in self.unit_list do
				if not u.dead and u.owner == zid and u.kind == U_TRANSPORT then
					u.troops = math.floor(u.troops * z_keep)
				end
			end
			local ht = self.o_hive_tile[zid]
			self.o_hive_frozen_until[zid] = self.tick + z_freeze
			self._d_hives_dirty = true
			if ht >= 0 and hive_hit[zid] then
				local cur_hp = self.o_hive_hp[zid]
				if cur_hp == nil or cur_hp <= 0 then
					cur_hp = z_max
				end
				local next_hp = math.max(0, cur_hp - 1)
				self.o_hive_hp[zid] = next_hp
				if next_hp <= 0 then
					self:_on_hive_destroyed(zid, id, ht)
					if self.phase == Defs.PHASE_PLAYING and readi32(owner, ht * 4) == zid then
						local nw = if id > 0 and self.o_alive[id] == 1 and SimState.touches(self, ht, id) then id else 0
						self:set_owner(ht, nw)
						purged += 1
					end
				else
					if self._d_bio_fx ~= nil then
						table.insert(self._d_bio_fx, { "antidote_hit", ht, zid, next_hp })
					end
				end
			else
				local cur_hp = if ht >= 0 then (self.o_hive_hp[zid] or z_max) else 0
				if self._d_bio_fx ~= nil then
					table.insert(self._d_bio_fx, { "antidote_hit", if ht >= 0 then ht else tile, zid, cur_hp })
				end
			end
			-- Once a strain's Bio-Hive is gone, an Antidote Drop finishes off tiny remaining spore pockets.
			if
				self.phase == Defs.PHASE_PLAYING
				and self.o_alive[zid] == 1
				and self.o_hive_tile[zid] < 0
				and self.o_tiles[zid] > 0
				and self.o_tiles[zid] * R.K_AREA <= (Rules.ZOMBIE_MIN_STRAIN_FULL_TILES or 120) * 1.5
			then
				for _, rt in self:owned_tiles(zid) do
					self:set_owner(rt, 0)
					purged += 1
				end
				self.o_killer[zid] = id
			end
		end
		if self._d_bio_fx ~= nil then
			table.insert(self._d_bio_fx, { "antidote_drop", tile, id, purged })
		end
		self._force_stats = true
	end

	--- Legacy antidote_drop intent routes through launch_nuke("antidote", tile) so Antidotes ALWAYS require a built S_ANTIDOTE.
	function C:antidote_drop(id: number, tile: number): boolean
		if self.game_mode ~= "zombie" or self:is_infected(id) then
			return false
		end
		return self:launch_nuke(id, "antidote", tile)
	end
end

return SimArsenal
