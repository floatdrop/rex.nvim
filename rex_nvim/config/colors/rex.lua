-- The colors of the Rex theme. Rex.app draws the numbers below in its current
-- theme: 1 to 6 are its red, green, yellow, blue, magenta and cyan, and higher
-- ones are shades between its background and text. They are chosen for a dark
-- theme. rex_nvim/init.lua turns them around for a light one.
vim.cmd("highlight clear")
vim.g.colors_name = "rex"
vim.o.termguicolors = false

local red, green, yellow, blue, magenta, cyan = 1, 2, 3, 4, 5, 6
local background, raised, line, selected, faint, dim = 16, 233, 234, 237, 241, 245

local groups = {
  Normal = {}, NormalFloat = {}, FloatBorder = { blue }, FloatTitle = { blue, bold = true }, WinSeparator = { faint },
  StatusLine = { nil, raised }, StatusLineNC = { dim, raised }, SignColumn = {}, FoldColumn = { faint }, Folded = { dim, line },
  LineNr = { faint }, CursorLineNr = { blue, bold = true }, CursorLine = { nil, line }, CursorColumn = { nil, line },
  NeoTreeCursorLine = { nil, selected },
  ColorColumn = { nil, line }, Visual = { nil, selected }, MatchParen = { yellow, selected, bold = true },
  Search = { background, yellow }, CurSearch = { background, magenta }, IncSearch = { background, magenta },
  Substitute = { background, red }, QuickFixLine = { nil, selected }, NonText = { faint }, Whitespace = { faint },
  SpecialKey = { faint }, EndOfBuffer = { faint }, Conceal = { dim }, Directory = { blue }, Title = { blue, bold = true },
  ErrorMsg = { red }, WarningMsg = { yellow }, MoreMsg = { green }, Question = { blue }, ModeMsg = { bold = true },
  Pmenu = {}, PmenuSel = { nil, selected, bold = true }, PmenuKind = { blue }, PmenuExtra = { dim }, PmenuBorder = { blue },
  PmenuMatch = { blue, bold = true }, PmenuMatchSel = { blue, selected, bold = true }, PmenuSbar = { nil, line },
  PmenuThumb = { nil, selected },

  Comment = { dim, italic = true }, String = { green }, Character = { green }, Constant = { cyan }, Number = { cyan },
  Boolean = { cyan }, Identifier = {}, Function = { blue }, Statement = { magenta }, Keyword = { magenta }, Operator = {},
  PreProc = { magenta }, Type = { yellow }, Special = { cyan }, Delimiter = {}, Tag = { blue }, Error = { red },
  Todo = { background, yellow, bold = true }, Underlined = { underline = true }, Added = { green }, Changed = { yellow },
  Removed = { red },
  ["@variable"] = {}, ["@variable.builtin"] = { red }, ["@constructor"] = { yellow }, ["@string.escape"] = { magenta },
  ["@string.special.url"] = { cyan, underline = true }, ["@tag.attribute"] = { yellow }, ["@tag.delimiter"] = { dim },
  ["@markup.heading"] = { blue, bold = true }, ["@markup.raw"] = { green }, ["@markup.link"] = { cyan, underline = true },
  ["@markup.list"] = { magenta }, ["@markup.quote"] = { dim, italic = true },

  DiagnosticError = { red }, DiagnosticWarn = { yellow }, DiagnosticInfo = { blue }, DiagnosticHint = { cyan },
  DiagnosticOk = { green }, DiagnosticUnnecessary = { dim }, DiagnosticDeprecated = { strikethrough = true },
  LspReferenceText = { nil, selected }, LspReferenceRead = { nil, selected }, LspReferenceWrite = { nil, selected },
  LspInlayHint = { faint }, LspCodeLens = { faint }, LspSignatureActiveParameter = { yellow, bold = true },
  DiffAdd = { nil, 22 }, DiffDelete = { nil, 52 }, DiffChange = { nil, 17 }, DiffText = { nil, 18, bold = true },

  GitSignsCurrentLineBlame = { faint }, FlashLabel = { background, magenta, bold = true }, FlashBackdrop = { faint },
  FlashMatch = { nil, selected }, WhichKey = { magenta }, WhichKeyDesc = {}, WhichKeyGroup = { blue }, WhichKeySeparator = { faint },
  SnacksPickerSearch = { yellow, bold = true, underline = true }, SnacksPickerDir = { dim }, SnacksPickerMatch = { blue, bold = true },
  SnacksPickerPrompt = { magenta }, SnacksPickerTotals = { dim }, SnacksPickerListCursorLine = { nil, selected }, SnacksPickerPreviewCursorLine = { nil, selected },
  RexInserted = { nil, 28, bold = true }, RexDeleted = { nil, 88, bold = true },
  ReviewNoteLine = { nil, 17 }, ReviewSuggestionLine = { nil, 23 }, ReviewIssueLine = { nil, 58 }, ReviewPraiseLine = { nil, 53 },
  MiniIconsAzure = { cyan }, MiniIconsBlue = { blue }, MiniIconsCyan = { cyan }, MiniIconsGreen = { green }, MiniIconsGrey = { dim },
  MiniIconsOrange = { yellow }, MiniIconsPurple = { magenta }, MiniIconsRed = { red }, MiniIconsYellow = { yellow },
}
for _, kind in ipairs({ "Error", "Warn", "Info", "Hint", "Ok" }) do
  groups["DiagnosticUnderline" .. kind] = { undercurl = true }
end

for name, group in pairs(groups) do
  vim.api.nvim_set_hl(0, name, {
    ctermfg = group[1], ctermbg = group[2], cterm = {
      bold = group.bold, italic = group.italic, underline = group.underline, undercurl = group.undercurl,
      strikethrough = group.strikethrough,
    },
  })
end
