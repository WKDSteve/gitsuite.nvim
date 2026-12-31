-- TESTS/gitsuite/conflict_palette_spec.lua -- the guard behind the conflict colours: which pair of hues is taken for a
-- background, and that the highlight groups follow `Normal` without a `ColorScheme` event.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
describe("gitsuite.features.conflict.palette", function()
  local palette = require("gitsuite.features.conflict.palette")

  -- { background, text } of `Normal`
  local SCHEMES = {
    ["tokyonight-storm"] = { 0x24283B, 0xC0CAF5 },
    ["tokyonight-night"] = { 0x1A1B26, 0xC0CAF5 },
    ["tokyonight-day"] = { 0xE1E2E7, 0x3760BF },
    gruvbox = { 0x282828, 0xEBDBB2 },
    everforest = { 0x2D353B, 0xD3C6AA },
    dracula = { 0x282A36, 0xF8F8F2 },
    ["rose-pine"] = { 0x191724, 0xE0DEF4 },
    ["solarized dark"] = { 0x002B36, 0x839496 },
    ["solarized light"] = { 0xFDF6E3, 0x657B83 },
    black = { 0x000000, 0xFFFFFF },
    white = { 0xFFFFFF, 0x202020 },
    ["a green one"] = { 0x10381C, 0xE0E0E0 },
    ["a purple one"] = { 0x3A1F5C, 0xE0E0E0 },
  }

  ---@return integer ours, integer theirs, GitSuite.Conflict.Choice
  local function tints(bg, fg)
    local choice = palette.choose(bg, fg)
    return palette.mix(bg, palette.HUES[choice.ours].rgb, choice.amount),
      palette.mix(bg, palette.HUES[choice.theirs].rgb, choice.amount),
      choice
  end

  it("measures as the standards do", function()
    assert.is_true(math.abs(palette.contrast(0x000000, 0xFFFFFF) - 21) < 0.01)
    assert.is_true(math.abs(palette.distance(0x000000, 0xFFFFFF) - 100) < 0.01)
    assert.equals(0, palette.distance(0x3FB950, 0x3FB950))
    assert.is_true(
      palette.distance(0x202020, 0xE0E0E0, true) < 0.01,
      "greys have no hue to differ in"
    )
    assert.equals(0x808080, palette.mix(0x000000, 0xFFFFFF, 0.5))
  end)

  it("both sides can be told from the background, from each other and from the text", function()
    for name, scheme in pairs(SCHEMES) do
      local bg, fg = scheme[1], scheme[2]
      local ours, theirs = tints(bg, fg)
      assert.is_true(palette.distance(ours, theirs) >= 9, name .. ": ours against theirs")
      for side, colour in pairs({ ours = ours, theirs = theirs }) do
        assert.is_true(palette.distance(bg, colour) >= 8, name .. ": " .. side)
        assert.is_true(palette.distance(bg, colour, true) >= 5, name .. ": the hue of " .. side)
        assert.is_true(
          palette.contrast(fg, colour) >= palette.text_floor(bg, fg),
          name .. ": text on " .. side
        )
      end
    end
  end)

  it("does not put violet on a navy background, but keeps it where it is clear", function()
    local _, _, navy = tints(0x24283B, 0xC0CAF5)
    assert.is_true(navy.theirs ~= "violet", navy.theirs)
    local _, _, brown = tints(0x282828, 0xEBDBB2)
    assert.equals("violet", brown.theirs)
  end)

  it("a background no pair is clear on still gets the best one", function()
    local _, _, choice = tints(0x808080, 0xFFFFFF)
    assert.is_true(choice.score < 1)
    for _, amount in ipairs(palette.AMOUNTS) do
      for _, ours in ipairs(palette.OURS) do
        for _, theirs in ipairs(palette.THEIRS) do
          local fixed = { ours = ours, theirs = theirs, strength = amount }
          assert.is_true(palette.choose(0x808080, 0xFFFFFF, fixed).score <= choice.score)
        end
      end
    end
  end)

  it("takes what the user fixed as it is and chooses only the rest", function()
    local bg, fg = 0x24283B, 0xC0CAF5
    local both = palette.choose(bg, fg, { ours = "blue", theirs = "#FFAA00", strength = 0.5 })
    assert.same({ "blue", "#FFAA00", 0.5 }, { both.ours, both.theirs, both.amount })
    local one = palette.choose(bg, fg, { ours = "magenta", theirs = "auto", strength = "auto" })
    assert.equals("magenta", one.ours)
    assert.is_true(one.score >= 1, "the other side goes with it: " .. one.theirs)
  end)

  it("knows a hue by name or #rrggbb and nothing else", function()
    assert.equals(0x3FB950, palette.hue("green").rgb)
    assert.equals(0xFFAA00, palette.hue("#ffaa00").rgb)
    assert.same(palette.HUES.amber.cterm, palette.hue("#ffaa00").cterm)
    for _, bad in ipairs({ "auto", "Green", "#fff", "#ggaa00", "", 5, false }) do
      assert.is_nil(palette.hue(bad))
    end
  end)

  it("the text of a marker line stays readable", function()
    for _, on in ipairs({ 0x2F6243, 0xDDDDDD, 0x808080, 0x000000 }) do
      assert.is_true(palette.contrast(on, palette.readable(on, 0x7A88CF)) >= 4.5)
    end
    assert.equals(
      0xC0CAF5,
      palette.readable(0x24283B, 0xC0CAF5),
      "the colorscheme's own where it is clear"
    )
  end)

  describe("the highlight groups", function()
    local NAMES = { "Ours", "OursMarker", "Theirs", "TheirsMarker", "Base", "Marker" }
    local highlights, normal, background

    local function bg(name)
      return vim.api.nvim_get_hl(0, { name = "GitSuiteConflict" .. name, link = false }).bg
    end

    local function clear()
      for _, name in ipairs(NAMES) do
        vim.cmd("highlight clear GitSuiteConflict" .. name)
      end
    end

    before_each(function()
      normal, background = vim.api.nvim_get_hl(0, { name = "Normal" }), vim.o.background
      vim.o.background = "dark"
      clear()
      package.loaded["gitsuite.features.conflict.highlights"] = nil
      highlights = require("gitsuite.features.conflict.highlights")
      vim.api.nvim_set_hl(0, "Normal", { bg = 0x282828, fg = 0xEBDBB2 })
      highlights.setup()
    end)

    after_each(function()
      vim.o.background = background
      vim.api.nvim_set_hl(0, "Normal", normal --[[@as vim.api.keyset.highlight]])
      clear()
      package.loaded["gitsuite.features.conflict.highlights"] = nil
    end)

    it("follow a changed Normal the next time a conflict is shown", function()
      local before = bg("Theirs")
      vim.api.nvim_set_hl(0, "Normal", { bg = 0x24283B, fg = 0xC0CAF5 })
      highlights.setup()
      local _, theirs = tints(0x24283B, 0xC0CAF5)
      assert.is_true(before ~= theirs)
      assert.equals(theirs, bg("Theirs"))
    end)

    it("are not set again while Normal is the same", function()
      local real, calls = vim.api.nvim_set_hl, 0
      vim.api.nvim_set_hl = function(...)
        calls = calls + 1
        return real(...)
      end
      local ok, err = pcall(highlights.setup)
      vim.api.nvim_set_hl = real
      assert(ok, err)
      assert.equals(0, calls)
    end)

    it("take the colours of the config, the next time a conflict is shown", function()
      local config = require("gitsuite.config")
      config.setup({ conflict = { colors = { theirs = "#ff8800", strength = 0.5 } } })
      highlights.setup()
      local got = bg("Theirs")
      config.setup()
      highlights.setup()
      assert.equals(palette.mix(0x282828, 0xFF8800, 0.5), got)
      assert.is_true(bg("Theirs") ~= got, "and the chosen ones again without it")
    end)

    it("leave one the user set alone, also when Normal changes", function()
      vim.api.nvim_set_hl(0, "GitSuiteConflictOurs", { bg = 0x123456 })
      vim.api.nvim_set_hl(0, "Normal", { bg = 0x24283B, fg = 0xC0CAF5 })
      highlights.setup()
      vim.api.nvim_set_hl(0, "Normal", { bg = 0x000000, fg = 0xFFFFFF })
      highlights.setup()
      assert.equals(0x123456, bg("Ours"))
    end)
  end)
end)
