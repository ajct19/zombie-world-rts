--!nonstrict
-- Port of scripts/ui/help_overlay.gd (UIHelpOverlay)
-- "How to play" overlay: illustrated sections (spawn, expand & attack, boats, economy, nukes,
-- alliances, victory) and the mouse/keyboard and touch controls. Scrolls on small screens.
--
-- Also defines two small containers the kit does not ship: Scroll (ScrollContainer, vertical)
-- and Grid (GridContainer), both with Godot layout semantics.

local UITheme = require("./UITheme")
local W = require("./Widgets")
local GlassPanel = require("./GlassPanel")
local UICtx = require("./UICtx")
local UIRules = require("./UIRules")
local Signal = UITheme.core("Signal")
local Defs = UICtx.core("Defs")

local HelpOverlay = W.class(W.Control)

-- =============================================================================================
-- Grid (GridContainer: columns, h_separation, v_separation)
-- =============================================================================================

local Grid = W.class(W.Control)
HelpOverlay.Grid = Grid

function Grid.new(columns: number, hsep: number?, vsep: number?)
	local self = setmetatable({}, Grid.__mt)
	W.Control._init(self)
	self._is_container = true
	self.columns = columns
	self.hsep = hsep or 4
	self.vsep = vsep or 4
	self:set_mouse_filter(W.MOUSE_IGNORE)
	return self
end

function Grid._cells(self): { any }
	local out = {}
	for _, c in ipairs(self.children) do
		if c.visible then
			table.insert(out, c)
		end
	end
	return out
end

function Grid._metrics(self): ({ number }, { number }, { boolean })
	local cells = self:_cells()
	local cols = math.max(1, self.columns)
	local cw, rh, cexp = {}, {}, {}
	for i, c in ipairs(cells) do
		local col = (i - 1) % cols + 1
		local row = (i - 1) // cols + 1
		local m = c:get_combined_minimum_size()
		cw[col] = math.max(cw[col] or 0, m.X)
		rh[row] = math.max(rh[row] or 0, m.Y)
		if bit32.band(c.size_flags_horizontal, W.EXPAND) ~= 0 then
			cexp[col] = true
		end
	end
	for col = 1, cols do
		cw[col] = cw[col] or 0
	end
	return cw, rh, cexp
end

function Grid._get_minimum_size(self): Vector2
	local cw, rh = self:_metrics()
	local w, h = 0, 0
	local nc, nr = 0, 0
	for _, v in ipairs(cw) do
		w += v
		nc += 1
	end
	for _, v in ipairs(rh) do
		h += v
		nr += 1
	end
	local total_h = h + math.max(0, nr - 1) * self.vsep
	if self.size.X > 0 and self._actual_w == math.floor(self.size.X) and self._actual_h ~= nil then
		total_h = self._actual_h
	end
	return Vector2.new(w + math.max(0, nc - 1) * self.hsep, total_h)
end

function Grid._sort_children(self)
	local cells = self:_cells()
	local cols = math.max(1, self.columns)
	local cw, _, cexp = self:_metrics()
	-- Expanding columns share the spare width (Godot: remaining space split between them).
	local total = 0
	local nexp = 0
	for col = 1, cols do
		total += cw[col]
		if cexp[col] then
			nexp += 1
		end
	end
	local spare = self.size.X - total - (cols - 1) * self.hsep
	if nexp > 0 and spare > 0 then
		for col = 1, cols do
			if cexp[col] then
				cw[col] += spare / nexp
			end
		end
	end
	-- Pass 1: apply exact column width to every cell and sort its subtree so nested autowrap
	-- labels recompute their height for the true column width before rows are measured.
	local nrows = math.ceil(#cells / cols)
	local rh = table.create(nrows, 0)
	for row = 1, nrows do
		for col = 1, cols do
			local c = cells[(row - 1) * cols + col]
			if c then
				local w = math.max(1, math.floor(cw[col]))
				c:_apply_rect(Vector2.zero, Vector2.new(w, math.max(c.size.Y, 1)))
				c:_sort_tree()
				local m = c:get_combined_minimum_size()
				rh[row] = math.max(rh[row], math.ceil(m.Y - 1e-6))
			end
		end
	end
	-- Pass 2: place every cell at its final (x, y, cw[col], rh[row]) and sort its subtree.
	local y = 0
	for row = 1, nrows do
		local x = 0
		for col = 1, cols do
			local c = cells[(row - 1) * cols + col]
			if c then
				self:fit_child_in_rect(c, Vector2.new(x, y), Vector2.new(cw[col], rh[row]))
				c:_sort_tree()
			end
			x += cw[col] + self.hsep
		end
		y += rh[row] + self.vsep
	end
	local total_h = if nrows > 0 then (y - self.vsep) else 0
	local cur_w = math.floor(self.size.X)
	if self._actual_w ~= cur_w or self._actual_h ~= total_h then
		self._actual_w = cur_w
		self._actual_h = total_h
		self:update_minimum_size()
	end
end

-- =============================================================================================
-- Scroll (ScrollContainer, vertical only)
-- =============================================================================================

local Scroll = W.class(W.Control)
HelpOverlay.Scroll = Scroll

function Scroll.new()
	local self = setmetatable({}, Scroll.__mt)
	W.Control._init(self, "ScrollingFrame")
	self._is_container = true
	local g = self.gui :: ScrollingFrame
	g.ScrollingDirection = Enum.ScrollingDirection.Y
	g.ScrollBarThickness = 6
	g.ScrollBarImageColor3 = Color3.new(1, 1, 1)
	g.ScrollBarImageTransparency = 0.82
	g.TopImage = "rbxasset://textures/ui/Scroll/scroll-middle.png"
	g.BottomImage = "rbxasset://textures/ui/Scroll/scroll-middle.png"
	g.VerticalScrollBarInset = Enum.ScrollBarInset.None
	g.ElasticBehavior = Enum.ElasticBehavior.WhenScrollable
	g.CanvasSize = UDim2.fromOffset(0, 0)
	g.ScrollingEnabled = true
	g.Active = true
	self:set_mouse_filter(W.MOUSE_PASS)
	return self
end

function Scroll._get_minimum_size(self): Vector2
	local w = 0
	for _, c in ipairs(self.children) do
		if c.visible then
			w = math.max(w, c:get_combined_minimum_size().X)
		end
	end
	return Vector2.new(w, 0)
end

function Scroll._sort_children(self)
	local h = 0
	local avail_w = math.max(1, self.size.X - 8)
	for _, c in ipairs(self.children) do
		if c.visible then
			-- Pass 1: propagate width into all nested cards/grids/autowrap labels synchronously.
			c:_apply_rect(Vector2.zero, Vector2.new(avail_w, math.max(c.size.Y, 1)))
			c:_sort_tree()
			-- Pass 2: measure converged height and lay out every child at final positions.
			local m = c:get_combined_minimum_size()
			c:_apply_rect(Vector2.zero, Vector2.new(avail_w, math.max(m.Y, 0)))
			c:_sort_tree()
			local m2 = c:get_combined_minimum_size()
			if math.abs(m2.Y - m.Y) > 1 then
				c:_apply_rect(Vector2.zero, Vector2.new(avail_w, math.max(m2.Y, 0)))
				c:_sort_tree()
				m = m2
			end
			h = math.max(h, m.Y)
		end
	end
	self._content_h = h + 16;
	(self.gui :: ScrollingFrame).CanvasSize = UDim2.fromOffset(0, math.floor((h + 16) * UITheme.scale + 0.5))
end

--- How far the content is scrolled, in logical px (Control.get_global_position subtracts it).
function Scroll._canvas_offset(self): Vector2
	return (self.gui :: ScrollingFrame).CanvasPosition / UITheme.scale
end

function Scroll.scroll_by(self, px: number)
	local g = self.gui :: ScrollingFrame
	local s = UITheme.scale
	local max_y = math.max(0, (self._content_h or 0) * s - g.AbsoluteWindowSize.Y)
	g.CanvasPosition = Vector2.new(0, math.clamp(g.CanvasPosition.Y + px * s, 0, max_y))
end

-- =============================================================================================
-- Help content
-- =============================================================================================

local function Rules()
	return UICtx.core("Rules")
end

--- Numbers and device verbs in the help text come from Rules and I18n, so text follows balance & locale changes.
function HelpOverlay._fill_rules(text: string, touch: boolean?): string
	local R = Rules()
	local is_touch = touch == true
	return UIRules.format(text, {
		traitor_s = tostring(Defs.round(R.TRAITOR_TICKS / R.TICK_RATE)),
		traitor_def = tostring(Defs.round(R.TRAITOR_DEFENSE_DEBUFF * 100.0)),
		spacing = tostring(Defs.round(R.STRUCT_MIN_DIST)),
		def_mag = tostring(Defs.round(R.DEFENSE_POST_MAG)),
		def_cost = tostring(Defs.round(R.DEFENSE_POST_COST)),
		sam_r = tostring(Defs.round(R.sam_range(1))),
		ws_retreat = tostring(
			Defs.round((tonumber(UIRules.rules_const("WARSHIP_RETREAT_FRAC", 0.75)) or 0.75) * 100.0)
		),
		post_shoot = if UIRules.rules_const("DEFENSE_POST_SHOOTS", false) == true
			then UICtx.t("help_post_shoot")
			else "",
		win = tostring(Defs.round(R.WIN_SHARE * 100.0)),
		click = UICtx.t(if is_touch then "help_verb_click_t" else "help_verb_click_d"),
		click_low = UICtx.t(if is_touch then "help_verb_click_low_t" else "help_verb_click_low_d"),
		rclick = UICtx.t(if is_touch then "help_verb_rclick_t" else "help_verb_rclick_d"),
		ratio_keys = UICtx.t(if is_touch then "help_ratio_keys_t" else "help_ratio_keys_d"),
		build_keys = UICtx.t(if is_touch then "help_build_keys_t" else "help_build_keys_d"),
	})
end

HelpOverlay.SECTIONS = {
	{
		icon = "skull",
		color = "green",
		wide = true,
		zombie_objects = true,
		title_key = "help_zombie_title",
		body_key = "help_zombie_text",
	},
	{
		icon = "target",
		color = "amber",
		title_key = "help_s2_title",
		body_key = "help_s2_body",
	},
	{
		icon = "attack",
		color = "orange",
		title_key = "help_s3_title",
		body_key = "help_s3_body",
	},
	{
		icon = "boat",
		color = "cyan",
		title_key = "help_s4_title",
		body_key = "help_s4_body",
	},
	{
		icon = "alliance",
		color = "violet",
		title_key = "help_s5_title",
		body_key = "help_s5_body",
	},
	{
		icon = "city",
		color = "gold",
		builds = true,
		wide = true,
		title_key = "help_s6_title",
		body_key = "help_s6_body",
	},
	{
		icon = "arsenal",
		color = "amber",
		arsenal_builds = true,
		wide = true,
		title_key = "help_s7_title",
		body_key = "help_s7_body",
	},
	{
		icon = "atom",
		color = "red",
		title_key = "help_s8_title",
		body_key = "help_s8_body",
	},
	{
		icon = "crown",
		color = "gold",
		title_key = "help_s9_title",
		body_key = "help_s9_body",
	},
}
HelpOverlay.LEGAL_KEYS = {
	"help_legal_1",
	"help_legal_2",
	"help_legal_3",
	"help_legal_4",
}
HelpOverlay.SOURCE_REPO = "ajct19/zombie-world-rts"
HelpOverlay.SOURCE_TIP_S = 4.0
HelpOverlay.KEYS_DESKTOP_COUNT = 15
HelpOverlay.KEYS_TOUCH_COUNT = 8

local COLORS = {
	amber = "AMBER",
	orange = "ORANGE",
	cyan = "CYAN",
	gold = "GOLD",
	green = "GREEN",
	red = "RED",
	violet = "VIOLET",
}

local function col(name: string): Color3
	local k = COLORS[name]
	return if k then UITheme[k] else UITheme.TEXT
end

function HelpOverlay.new(c: any)
	local self = setmetatable({}, HelpOverlay.__mt)
	W.Control._init(self)
	self.ctx = c
	self.closed = Signal.new()
	self.is_open = false
	self._built_compact = -1
	self._scroll = nil
	self:set_anchors_and_offsets_preset(W.PRESET_FULL_RECT)
	self:set_mouse_filter(W.MOUSE_STOP)
	self:set_visible(false)
	-- Input sink (Godot mouse_filter STOP while open; RadialMenu's Blocker): Active frames don't stop a
	-- click reaching a button behind them, only a button on top does (2026-10-25: a click on the window
	-- pressed the title's Play Solo / JOIN underneath). Under the dim and the window (kit children are
	-- ZIndex 11+), so the dim still sees presses outside the window.
	UICtx.make("TextButton", {
		Name = "Blocker",
		BackgroundTransparency = 1,
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromScale(1, 1),
		Active = true,
		Selectable = false,
		ZIndex = 1,
	}, self.gui)
	self._dim = W.ColorRect.new(UITheme.SCRIM)
	self._dim:set_anchors_and_offsets_preset(W.PRESET_FULL_RECT)
	self._dim:set_mouse_filter(W.MOUSE_STOP)
	self._dim.gui_input:Connect(function(e)
		-- (a press on the window's own ground reaches the dim too: only one outside it closes)
		if e.pressed and not self._panel:has_global_point(e.global_position) then
			self:close()
		end
	end)
	self:add_child(self._dim)
	self._panel = GlassPanel.new(0.0, 0.0, 18, true, 34)
	self._panel:set_tint(UITheme.GLASS_SOLID)
	self:add_child(self._panel)
	return self
end

function HelpOverlay._build(self)
	for _, ch in ipairs(self._panel:get_children()) do
		ch:queue_free()
	end
	local ctx = self.ctx
	local compact = ctx.compact
	self._built_compact = if compact then 1 else 0
	local v = UITheme.vbox(0)
	self._panel:add_child(v)
	-- Header
	local hm = W.Margin.new()
	hm:set_mouse_filter(W.MOUSE_IGNORE)
	for _, side in ipairs({ "left", "right" }) do
		hm:add_theme_constant_override("margin_" .. side, if not compact then 28 else 16)
	end
	hm:add_theme_constant_override("margin_top", if not compact then 22 else 12)
	hm:add_theme_constant_override("margin_bottom", if not compact then 14 else 8)
	local head = UITheme.hbox(14)
	hm:add_child(head)
	local hic = UITheme.icon_rect("help", if not compact then 28.0 else 22.0, UITheme.AMBER)
	hic.size_flags_vertical = W.SHRINK_CENTER
	head:add_child(hic)
	local tv = UITheme.vbox(2)
	tv.size_flags_horizontal = W.EXPAND_FILL
	tv.size_flags_vertical = W.SHRINK_CENTER
	tv:add_child(UITheme.label(UICtx.t("help_title"), if not compact then 24 else 18, 800, UITheme.TEXT, 3))
	local paused = ctx:mode() == UICtx.MODE_SOLO and ctx:in_match()
	tv:add_child(
		UITheme.label(
			UICtx.t("help_sub") .. (if paused then UICtx.t("help_paused") else ""),
			13,
			500,
			UITheme.TEXT_2
		)
	)
	head:add_child(tv)
	local close_b = UITheme.button("", "GlassButton", "close", 44.0)
	close_b.expand_icon = true
	close_b.icon_alignment = W.ALIGN_CENTER
	close_b:add_theme_constant_override("icon_max_width", 14)
	close_b:set_min_size(Vector2.new(44, 44))
	close_b.size_flags_vertical = W.SHRINK_CENTER
	close_b.pressed:Connect(function()
		self:close()
	end)
	head:add_child(close_b)
	v:add_child(hm)
	v:add_child(UITheme.hdivider())

	local scroll = Scroll.new()
	scroll.size_flags_vertical = W.EXPAND_FILL
	self._scroll = scroll
	v:add_child(scroll)
	local body_m = W.Margin.new()
	body_m:set_mouse_filter(W.MOUSE_IGNORE)
	body_m.size_flags_horizontal = W.EXPAND_FILL
	for _, side2 in ipairs({ "left", "right" }) do
		body_m:add_theme_constant_override("margin_" .. side2, if not compact then 24 else 12)
	end
	body_m:add_theme_constant_override("margin_top", if not compact then 18 else 10)
	body_m:add_theme_constant_override("margin_bottom", if not compact then 22 else 12)
	scroll:add_child(body_m)
	local body = UITheme.vbox(18)
	body.size_flags_horizontal = W.EXPAND_FILL
	body_m:add_child(body)
	-- Two cards per row on wide screens; "wide" sections span the full row.
	local row = nil
	for i, d in ipairs(HelpOverlay.SECTIONS) do
		local card = self:_section(i, d)
		if compact or d.wide then
			body:add_child(card)
			row = nil
			continue
		end
		if row == nil then
			row = UITheme.hbox(14)
			row.size_flags_horizontal = W.EXPAND_FILL
			body:add_child(row)
		end
		row:add_child(card)
		if row:get_child_count() >= 2 then
			row = nil
		end
	end
	body:add_child(self:_controls())
	body:add_child(self:_legal())
	body:add_child(self:_source())
end

local function card_panel(mh: number, mv: number)
	local card = W.Panel.new()
	card:set_mouse_filter(W.MOUSE_IGNORE)
	card:add_theme_stylebox_override(
		"panel",
		UITheme.flat(UITheme.rgba(1, 1, 1, 0.035), 12, UITheme.rgba(1, 1, 1, 0.07), 1, mh, mv)
	)
	return card
end

function HelpOverlay._panel_width(self): number
	local ctx = self.ctx
	local area = ctx:clear_rect()
	local margin_x = if not ctx.compact then 24.0 else 8.0
	return math.max(320.0, math.min(1080.0, area.Width - margin_x * 2.0))
end

function HelpOverlay._item_grid(self, entries: { { icon: string, color: Color3, title: string, blurb: string } })
	local cols = if self.ctx.compact or self:_panel_width() < 740 then 1 else 2
	local g = Grid.new(cols, 12, 10)
	g.size_flags_horizontal = W.EXPAND_FILL
	for _, e in ipairs(entries) do
		local sub = W.Panel.new()
		sub:set_mouse_filter(W.MOUSE_IGNORE)
		sub.size_flags_horizontal = W.EXPAND_FILL
		sub:add_theme_stylebox_override(
			"panel",
			UITheme.flat(UITheme.rgba(1, 1, 1, 0.042), 10, UITheme.rgba(1, 1, 1, 0.085), 1, 12.0, 10.0)
		)
		local item = UITheme.hbox(10)
		item.size_flags_horizontal = W.EXPAND_FILL
		local chip = W.Panel.new()
		chip:set_mouse_filter(W.MOUSE_IGNORE)
		chip:set_min_size(Vector2.new(32, 32))
		chip.size_flags_vertical = W.SHRINK_BEGIN
		chip:add_theme_stylebox_override(
			"panel",
			UITheme.flat(UITheme.c(e.color, 0.14), 8, UITheme.c(e.color, 0.38), 1)
		)
		local ic = UITheme.icon_rect(e.icon, 16.0, e.color)
		ic.size_flags_horizontal = W.SHRINK_CENTER
		ic.size_flags_vertical = W.SHRINK_CENTER
		chip:add_child(ic)
		item:add_child(chip)
		local tv = UITheme.vbox(3)
		tv.size_flags_horizontal = W.EXPAND_FILL
		local tl = UITheme.label(e.title, 13, 700, UITheme.TEXT)
		tl:set_autowrap(true)
		tl:set_min_size(Vector2.new(120, 0))
		tv:add_child(tl)
		local bl = UITheme.label(e.blurb, 12, 500, UITheme.TEXT_2)
		bl:set_autowrap(true)
		bl:set_min_size(Vector2.new(120, 0))
		tv:add_child(bl)
		item:add_child(tv)
		sub:add_child(item)
		g:add_child(sub)
	end
	return g
end

function HelpOverlay._section(self, n: number, d: any)
	local ctx = self.ctx
	local c = col(d.color)
	local card = card_panel(18.0, 16.0)
	card.size_flags_horizontal = W.EXPAND_FILL
	local v = UITheme.vbox(10)
	v.size_flags_horizontal = W.EXPAND_FILL
	-- Clean top header bar: compact tinted badge + section index + bold title (leaves full card width below)
	local head = UITheme.hbox(10)
	head.size_flags_horizontal = W.EXPAND_FILL
	head:add_child(self:_medallion(d.icon, c))
	local tr = UITheme.hbox(8)
	tr.size_flags_horizontal = W.EXPAND_FILL
	tr.size_flags_vertical = W.SHRINK_CENTER
	local num = UITheme.label(string.format("%02d", n), 12, 800, c, 1)
	num.size_flags_vertical = W.SHRINK_CENTER
	tr:add_child(num)
	local title = UICtx.t(d.title_key)
	local tlbl = UITheme.label(title, 16, 700, UITheme.TEXT)
	tlbl:set_autowrap(true)
	tlbl:set_min_size(Vector2.new(140, 0))
	tlbl.size_flags_horizontal = W.EXPAND_FILL
	tlbl.size_flags_vertical = W.SHRINK_CENTER
	tr:add_child(tlbl)
	head:add_child(tr)
	v:add_child(head)
	local body = HelpOverlay._fill_rules(UICtx.t(d.body_key), ctx.touch)
	local t = UITheme.label(body, 13, 500, UITheme.TEXT_2)
	t:set_autowrap(true)
	t:set_min_size(Vector2.new(160, 0))
	v:add_child(t)
	if d.zombie_objects then
		v:add_child(self:_item_grid({
			{
				icon = "skull",
				color = UITheme.BIO_EMERALD,
				title = UICtx.t("help_zobj_hive_t"),
				blurb = UICtx.t("help_zobj_hive_b"),
			},
			{
				icon = "defense",
				color = UITheme.GOLD,
				title = UICtx.t("bunker_title"),
				blurb = UICtx.t("bunker_blurb"),
			},
			{
				icon = "biolab",
				color = UITheme.CYAN,
				title = UICtx.t("unit_biolab_title"),
				blurb = UIRules.blurb("biolab"),
			},
			{
				icon = "antidote",
				color = UITheme.CYAN,
				title = UICtx.t("unit_antidote_title"),
				blurb = UIRules.blurb("antidote"),
			},
			{
				icon = "curelab",
				color = UITheme.VIOLET,
				title = UICtx.t("unit_curelab_title"),
				blurb = UIRules.blurb("curelab"),
			},
			{
				icon = "spore",
				color = UITheme.BIO_EMERALD,
				title = UICtx.t("help_zobj_spore_t"),
				blurb = UICtx.t("help_zobj_spore_b"),
			},
		}))
	elseif d.builds then
		local items = {}
		for _, k in ipairs(UIRules.BUILD_KINDS) do
			table.insert(items, {
				icon = k,
				color = UITheme.GOLD,
				title = UICtx.t("unit_" .. k .. "_title"),
				blurb = UIRules.blurb(k),
			})
		end
		v:add_child(self:_item_grid(items))
	elseif d.arsenal_builds then
		local items = {}
		for _, k in ipairs(UIRules.ARSENAL) do
			table.insert(items, {
				icon = k,
				color = UITheme.AMBER,
				title = UICtx.t("unit_" .. k .. "_title"),
				blurb = UIRules.blurb(k),
			})
		end
		v:add_child(self:_item_grid(items))
	end
	card:add_child(v)
	return card
end

--- Compact round icon badge with a soft coloured glow for section headers.
function HelpOverlay._medallion(self, icon_name: string, c: Color3)
	local wrap = W.Control.new()
	wrap:set_mouse_filter(W.MOUSE_IGNORE)
	wrap.size_flags_vertical = W.SHRINK_CENTER
	wrap:set_min_size(Vector2.new(36, 36))
	local glow = UICtx.make("ImageLabel", {
		Name = "Glow",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(52 / 36, 52 / 36),
		Image = UICtx.shapes().disc_glow or "",
		ImageColor3 = c,
		ZIndex = 1,
	}, wrap.gui)
	wrap:_part(glow, "ImageTransparency", 0.18)
	local p = W.Panel.new()
	p:set_mouse_filter(W.MOUSE_IGNORE)
	p:set_anchors_and_offsets_preset(W.PRESET_FULL_RECT)
	p:add_theme_stylebox_override("panel", UITheme.flat(UITheme.c(c, 0.14), 18, UITheme.c(c, 0.55), 1))
	local ic = UITheme.icon_rect(icon_name, 19.0, c)
	ic.size_flags_horizontal = W.SHRINK_CENTER
	ic.size_flags_vertical = W.SHRINK_CENTER
	p:add_child(ic)
	wrap:add_child(p)
	return wrap
end

function HelpOverlay._controls(self)
	local ctx = self.ctx
	local card = card_panel(18.0, 16.0)
	local v = UITheme.vbox(12)
	card:add_child(v)
	local hr = UITheme.hbox(10)
	local lic = UITheme.icon_rect("layers", 18.0, UITheme.CYAN)
	lic.size_flags_vertical = W.SHRINK_CENTER
	hr:add_child(lic)
	hr:add_child(UITheme.label(UICtx.t("help_controls_title"), 14, 800, UITheme.TEXT, 2))
	v:add_child(hr)
	local stack = ctx.compact or self:_panel_width() < 860
	local cols = if stack then UITheme.vbox(18) else UITheme.hbox(28)
	cols.size_flags_horizontal = W.EXPAND_FILL
	v:add_child(cols)
	local desktop_keys = {}
	for i = 1, HelpOverlay.KEYS_DESKTOP_COUNT do
		table.insert(desktop_keys, { UICtx.t("help_kd_" .. i .. "_k"), UICtx.t("help_kd_" .. i .. "_v") })
	end
	local touch_keys = {}
	for i = 1, HelpOverlay.KEYS_TOUCH_COUNT do
		table.insert(touch_keys, { UICtx.t("help_kt_" .. i .. "_k"), UICtx.t("help_kt_" .. i .. "_v") })
	end
	cols:add_child(self:_key_list(UICtx.t("help_ctrl_desktop"), desktop_keys))
	cols:add_child(self:_key_list(UICtx.t("help_ctrl_touch"), touch_keys))
	return card
end

function HelpOverlay._legal(self)
	local card = card_panel(18.0, 16.0)
	local v = UITheme.vbox(8)
	card:add_child(v)
	v:add_child(UITheme.label(UICtx.t("help_legal_title"), 14, 800, UITheme.TEXT, 2))
	for _, key in ipairs(HelpOverlay.LEGAL_KEYS) do
		local t = UITheme.label(UICtx.t(key), 12, 500, UITheme.TEXT_3)
		t:set_autowrap(true)
		t:set_min_size(Vector2.new(220, 0))
		t.size_flags_horizontal = W.EXPAND_FILL
		v:add_child(t)
	end
	return card
end

--- "Source  [<GitHub mark> ajct19/zombie-world-rts]", centred below the credits card.
function HelpOverlay._source(self)
	local row = UITheme.hbox(4)
	row.size_flags_horizontal = W.SHRINK_CENTER
	local cap = UITheme.label(UICtx.t("help_source_lbl"), 13, 500, UITheme.TEXT_3)
	cap.size_flags_vertical = W.SHRINK_CENTER
	row:add_child(cap)
	local b = UITheme.button(HelpOverlay.SOURCE_REPO, "GhostButton", "github", 40.0)
	b:set_font_size(13)
	b:add_theme_constant_override("icon_max_width", 18)
	b.size_flags_vertical = W.SHRINK_CENTER
	b.pressed:Connect(function()
		self:_show_source_tip(b)
	end)
	row:add_child(b)
	return row
end

--- The tooltip card above the repo name (forced, so taps show it too); it hides after SOURCE_TIP_S,
--- or with the window (the card drops an anchor that is no longer visible).
function HelpOverlay._show_source_tip(self, b: any)
	self.ctx:show_hint(b, {
		title = UICtx.t("help_source_tip_title"),
		body = UICtx.t("help_source_tip_body"),
	}, true)
	self._tip_serial = (self._tip_serial or 0) + 1
	local serial = self._tip_serial
	task.delay(HelpOverlay.SOURCE_TIP_S, function()
		if self._tip_serial == serial then
			self.ctx:hide_hint(b)
		end
	end)
end

--- Key cap: StyleBoxFlat(white 0.09, r 6, border white 0.2, 1 px, 2 px bottom border).
local function keycap(text: string)
	local cap = W.Panel.new()
	cap:set_mouse_filter(W.MOUSE_IGNORE)
	local sb = UITheme.flat(UITheme.rgba(1, 1, 1, 0.09), 6, UITheme.rgba(1, 1, 1, 0.2), 1, 8.0, 2.0)
	sb.margin = { 8.0, 2.0, 8.0, 3.0 }
	cap:add_theme_stylebox_override("panel", sb)
	cap.size_flags_horizontal = W.SHRINK_BEGIN
	local lip = UICtx.make("Frame", {
		Name = "Lip",
		BorderSizePixel = 0,
		BackgroundColor3 = Color3.new(1, 1, 1),
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -1),
		Size = UDim2.new(1, -8, 0, 1),
		ZIndex = 5,
	}, cap.gui)
	cap:_part(lip, "BackgroundTransparency", 0.2)
	cap:add_child(UITheme.label(text, 11, 700, UITheme.TEXT))
	return cap
end

function HelpOverlay._key_list(self, title: string, keys: any)
	local v = UITheme.vbox(8)
	v.size_flags_horizontal = W.EXPAND_FILL
	v:add_child(UITheme.caption(title, 11, UITheme.TEXT_3))
	local g = Grid.new(2, 12, 8)
	g.size_flags_horizontal = W.EXPAND_FILL
	for _, k in ipairs(keys) do
		local cap = keycap(k[1])
		cap.size_flags_vertical = W.SHRINK_BEGIN
		g:add_child(cap)
		local d = UITheme.label(k[2], 13, 500, UITheme.TEXT_2)
		d:set_autowrap(true)
		d:set_min_size(Vector2.new(100, 0))
		d.size_flags_horizontal = W.EXPAND_FILL
		d.size_flags_vertical = W.SHRINK_BEGIN
		g:add_child(d)
	end
	v:add_child(g)
	return v
end

function HelpOverlay.refresh_locale(self)
	if self.is_open then
		self:_build()
		self:_place()
	end
end

function HelpOverlay.apply_layout(self)
	local narrow = if self:_panel_width() < 860 then 1 else 0
	if
		self.is_open
		and (self._built_compact ~= (if self.ctx.compact then 1 else 0) or self._built_narrow ~= narrow)
	then
		self._built_narrow = narrow
		self:_build()
	end
	self:_place()
end

function HelpOverlay._place(self)
	local ctx = self.ctx
	local area = ctx:clear_rect()
	local margin_x = if not ctx.compact then 24.0 else 8.0
	local margin_y = if not ctx.compact then 28.0 else 6.0
	local w = math.min(1080.0, area.Width - margin_x * 2.0)
	local h = math.min(820.0, area.Height - margin_y * 2.0)
	local p = area.Min + (Vector2.new(area.Width, area.Height) - Vector2.new(w, h)) * 0.5
	p = Vector2.new(math.floor(p.X + 0.5), math.floor(p.Y + 0.5))
	self._panel:set_min_size(Vector2.new(w, h))
	self._panel:set_offsets(p.X, p.Y, p.X + w, p.Y + h)
	self._panel:reset_size()
end

function HelpOverlay.open(self)
	if self.is_open then
		return
	end
	self.is_open = true
	self:_build()
	self:_place()
	self:set_visible(true)
	self:set_modulate_a(1.0)
	self._panel:set_modulate_a(1.0)
	self._dim:set_modulate_a(0.0)
	W.fade(self._dim, 1.0, 0.25)
	UICtx.pop_in(self._panel, 0.0, 0.95, 0.35)
	self.ctx:sfx("open")
end

function HelpOverlay.close(self)
	if not self.is_open then
		return
	end
	self.is_open = false
	self.ctx:sfx("close")
	local t = self:create_tween():set_parallel(true)
	t:tween_property(self._dim, "modulate:a", 0.0, 0.2)
	t:tween_property(self._panel, "modulate:a", 0.0, 0.18)
	t:chain():tween_callback(function()
		if not self.is_open then
			self:set_visible(false)
		end
	end)
	self.closed:Fire()
end

function HelpOverlay.scroll_by(self, px: number)
	if self._scroll ~= nil then
		self._scroll:scroll_by(px)
	end
end

return HelpOverlay
