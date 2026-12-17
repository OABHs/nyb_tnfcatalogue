local ROWS_PER_CHUNK = 15
local SEARCH_DEBOUNCE_SEC = 0.12
local MAX_RECENT_ITEMS = 30
local RECENT_PROP_KEY = "nyb_tnfcatalogue_recent"

local TILE_PIECE_FALLBACKS = {
  "base",
  "midPlatform",
  "icon",
  "doublePlatform",
  "leftPlatform",
  "rightPlatform",
  "C",
  "H",
  "SINGLE"
}

local templateCache = {}

local function loadRecentIds()
  local list = {}
  local raw = player.getProperty(RECENT_PROP_KEY)
  if type(raw) == "string" and raw ~= "" then
    for token in raw:gmatch("[^|]+") do
      table.insert(list, token)
    end
  end
  return list
end

local function saveRecentIds(list)
  player.setProperty(RECENT_PROP_KEY, table.concat(list, "|"))
end

function init()
  self.allEntries = {}
  self.entriesByKind = {
    all = self.allEntries,
    tile = {},
    object = {}
  }
  self.entryById = {}
  self.filteredEntries = {}
  self.currentCategory = "all"
  self.searchQuery = ""
  self.lastAppliedQuery = nil
  self.lastAppliedCategory = nil
  self.lastScrollY = nil
  self.searchDirty = false
  self.searchTimer = 0
  self.renderedRows = 0
  self.totalRows = 0
  self.helpOpen = false

  local defParams = root.assetJson("/items/defaultParameters.config")
  self.defaultMaxStack = (defParams and defParams.defaultMaxStack) or 1000

  widget.registerMemberCallback("itemScrollArea.rowList", "onCardClick", onCardClick)
  widget.setText("countInput", "1")
  widget.setText("searchInput", "")

  local ok, cached = pcall(root.assetJson, "/nyb_tnfcatalogue_cache.json")
  if ok and type(cached) == "table" then
    for _, entry in ipairs(cached) do
      if entry.id and not self.entryById[entry.id] then
        local okType, iType = pcall(root.itemType, entry.id)
        if okType and iType and iType ~= "" then
          table.insert(self.allEntries, entry)
          self.entryById[entry.id] = entry
          if entry.kind == "tile" then
            table.insert(self.entriesByKind.tile, entry)
          elseif entry.kind == "object" then
            table.insert(self.entriesByKind.object, entry)
          end
        end
      end
    end

    self.recentIds = {}
    local seenRecent = {}
    for _, id in ipairs(loadRecentIds()) do
      if self.entryById[id] and not seenRecent[id] then
        seenRecent[id] = true
        table.insert(self.recentIds, id)
        if #self.recentIds >= MAX_RECENT_ITEMS then break end
      end
    end

    applyFilter(true)
  else
    self.recentIds = {}
    sb.logError("[nyb_tnfcatalogue] Cache missing or invalid: %s", tostring(cached))
    widget.setText("countLabel", "Cache ERR")
  end
end

local function isValidFrameImage(imgPath)
  local ok, region = pcall(root.nonEmptyRegion, imgPath)
  return ok and region and (region[3] > region[1]) and (region[4] > region[2])
end

local function replaceImagePlaceholders(rawImg)
  return rawImg
    :gsub("<color>", "default")
    :gsub("<key>", "default")
    :gsub("<direction>", "left")
    :gsub("<orientation>", "default")
    :gsub("<state>", "off")
    :gsub("<variant>", "0")
    :gsub("<level>", "1")
    :gsub("<seed>", "0")
end

local function resolveRawImageCandidate(dir, rawImg)
  if type(rawImg) ~= "string" or rawImg == "" then return nil end

  rawImg = replaceImagePlaceholders(rawImg)
  local baseFile, frameTag = rawImg:match("^([^:]+):?(.*)$")
  if not baseFile then return nil end

  baseFile = baseFile:gsub("<[^>]+>", "default")
  if baseFile:sub(1, 1) ~= "/" then
    baseFile = dir .. baseFile
  end

  if frameTag and frameTag ~= "" then
    frameTag = frameTag:gsub("<frame>", "0"):gsub("<[^>]+>", "0")
    local ok, frameData = pcall(root.assetFrames, baseFile)
    if ok and type(frameData) == "table" then
      local candidates = {
        frameTag,
        "default.0", "default.1", "default",
        "idle.0", "idle.1",
        "off.0", "off.1", "off",
        "closed.0", "closed.1", "closed",
        "left.0", "right.0", "0"
      }
      if frameData.frames then
        for _, cand in ipairs(candidates) do
          if frameData.frames[cand] then
            local full = baseFile .. ":" .. cand
            if isValidFrameImage(full) then return full end
          end
        end
        for k in pairs(frameData.frames) do
          local full = baseFile .. ":" .. k
          if isValidFrameImage(full) then return full end
        end
      end

      if frameData.frameGrid and type(frameData.frameGrid.names) == "table" then
        for _, row in ipairs(frameData.frameGrid.names) do
          if type(row) == "table" then
            for _, name in ipairs(row) do
              if type(name) == "string" and name ~= "" then
                local full = baseFile .. ":" .. name
                if isValidFrameImage(full) then return full end
              end
            end
          end
        end
      end
    end
    return nil
  end

  return isValidFrameImage(baseFile) and baseFile or nil
end

local function resolveObjectPlacedImage(entry)
  local dir = entry.path:match("^(.*[/\\])") or "/"

  if entry.imgHints then
    for _, rawImg in ipairs(entry.imgHints) do
      local resolved = resolveRawImageCandidate(dir, rawImg)
      if resolved then return resolved end
    end
  end

  if entry.iconHint and entry.iconHint ~= "" then
    return resolveRawImageCandidate(dir, entry.iconHint)
  end

  return nil
end

local function getTemplateTileRect(templatePath)
  if not templatePath or templatePath == "" then return nil end
  if templateCache[templatePath] ~= nil then
    return templateCache[templatePath] or nil
  end

  local ok, tpl = pcall(root.assetJson, templatePath)
  if ok and type(tpl) == "table" and type(tpl.pieces) == "table" then
    local pieces = tpl.pieces
    local piece = nil

    if type(tpl.representativePiece) == "string" and type(pieces[tpl.representativePiece]) == "table" then
      piece = pieces[tpl.representativePiece]
    else
      for _, key in ipairs(TILE_PIECE_FALLBACKS) do
        if type(pieces[key]) == "table" then
          piece = pieces[key]
          break
        end
      end
    end

    if piece and type(piece.texturePosition) == "table" and #piece.texturePosition >= 2 then
      local px = tonumber(piece.texturePosition[1])
      local py = tonumber(piece.texturePosition[2])
      local sz = type(piece.textureSize) == "table" and piece.textureSize or { 8, 8 }
      local w = tonumber(sz[1]) or 8
      local h = tonumber(sz[2]) or 8
      if px and py and w > 0 and h > 0 then
        local rect = { x = px, y = py, w = w, h = h }
        templateCache[templatePath] = rect
        return rect
      end
    end
  end

  templateCache[templatePath] = false
  return nil
end

local function getMatItemIconFallback(itemDrop, fallbackDir)
  local okItem, itemCfg = pcall(root.itemConfig, itemDrop)
  if okItem and itemCfg and itemCfg.config and type(itemCfg.config.inventoryIcon) == "string" then
    local icon = itemCfg.config.inventoryIcon
    if icon:sub(1, 1) ~= "/" then
      icon = (itemCfg.directory or fallbackDir) .. icon
    end
    if isValidFrameImage(icon) then return icon end
  end
  return nil
end

local function resolveMaterialPlacedImage(entry)
  local dir = entry.path:match("^(.*[/\\])") or "/"
  local tex = entry.tex
  if not tex then
    return getMatItemIconFallback(entry.id, dir)
  end

  tex = replaceImagePlaceholders(tex):gsub("<[^>]+>", "default")
  if tex:sub(1, 1) ~= "/" then
    tex = dir .. tex
  end

  local okSize, size = pcall(root.imageSize, tex)
  if not okSize or not size or size[1] <= 0 or size[2] <= 0 then
    return getMatItemIconFallback(entry.id, dir)
  end

  local imgW, imgH = size[1], size[2]
  local rect = getTemplateTileRect(entry.tpl)
  if rect then
    local x1 = rect.x
    local x2 = math.min(rect.x + rect.w, imgW)
    local y2 = imgH - rect.y
    local y1 = imgH - (rect.y + rect.h)
    if x2 > x1 and y1 >= 0 and y2 <= imgH then
      return string.format("%s?crop=%d;%d;%d;%d", tex, x1, y1, x2, y2)
    end
  end

  return getMatItemIconFallback(entry.id, dir)
end

local function ensureEntryImage(entry)
  if entry.image ~= nil then
    return entry.image
  end

  if entry.kind == "object" then
    entry.image = resolveObjectPlacedImage(entry) or ""
    entry.imgHints = nil
    entry.iconHint = nil
  else
    entry.image = resolveMaterialPlacedImage(entry) or ""
    entry.tex = nil
    entry.tpl = nil
  end

  return entry.image
end

local function parseSingleGroup(groupStr)
  local includes = {}
  local excludes = {}
  local q = groupStr:lower()

  q = q:gsub('(%-?)"([^"]*)"', function(prefix, phrase)
    if phrase ~= "" then
      table.insert(prefix == "-" and excludes or includes, phrase)
    end
    return " "
  end)

  q = q:gsub('"', " ")

  for word in q:gmatch("%S+") do
    if word:sub(1, 1) == "-" then
      local term = word:sub(2)
      if term ~= "" then table.insert(excludes, term) end
    else
      table.insert(includes, word)
    end
  end

  return includes, excludes
end

local function parseSearchQuery(query)
  local groups = {}
  if not query or query == "" then return groups end

  local masked = query:gsub('"([^"]*)"', function(phrase)
    return '"' .. phrase:gsub("%+", "\1") .. '"'
  end)

  local normalized = masked:gsub("%s+%+%s+", "\2")
  for part in normalized:gmatch("[^\2]+") do
    local inc, exc = parseSingleGroup(part:gsub("\1", "+"))
    if #inc > 0 or #exc > 0 then
      table.insert(groups, { includes = inc, excludes = exc })
    end
  end

  return groups
end

local function matchesGroup(haystack, group)
  for i = 1, #group.includes do
    if not haystack:find(group.includes[i], 1, true) then return false end
  end
  for i = 1, #group.excludes do
    if haystack:find(group.excludes[i], 1, true) then return false end
  end
  return true
end

local function matchesQuery(entry, groups)
  if #groups == 0 then return true end
  local haystack = entry.search or ""
  for i = 1, #groups do
    if matchesGroup(haystack, groups[i]) then return true end
  end
  return false
end

local function setCardVisible(cardPrefix, visible)
  widget.setVisible(cardPrefix .. "Bg", visible)
  widget.setVisible(cardPrefix .. "Btn", visible)
  widget.setVisible(cardPrefix .. "Placed", visible)
  widget.setVisible(cardPrefix .. "Slot", visible)
  widget.setVisible(cardPrefix .. "Name", visible)
  widget.setVisible(cardPrefix .. "Mod", visible)
end

function applyFilter(force)
  local trimmed = (self.searchQuery or ""):match("^%s*(.-)%s*$") or ""
  if not force and trimmed == self.lastAppliedQuery and self.currentCategory == self.lastAppliedCategory then
    return
  end
  self.lastAppliedQuery = trimmed
  self.lastAppliedCategory = self.currentCategory

  self.filteredEntries = {}
  local groups = parseSearchQuery(trimmed)

  if self.currentCategory == "recent" then
    for _, id in ipairs(self.recentIds) do
      local entry = self.entryById[id]
      if entry and matchesQuery(entry, groups) then
        table.insert(self.filteredEntries, entry)
      end
    end
  else
    local sourceList = self.entriesByKind[self.currentCategory] or self.allEntries
    if #groups == 0 then
      self.filteredEntries = sourceList
    else
      for i = 1, #sourceList do
        local entry = sourceList[i]
        if matchesQuery(entry, groups) then
          table.insert(self.filteredEntries, entry)
        end
      end
    end
  end

  widget.setText("countLabel", tostring(#self.filteredEntries) .. " items")
  widget.clearListItems("itemScrollArea.rowList")

  self.renderedRows = 0
  self.totalRows = math.ceil(#self.filteredEntries / 3)
  self.lastScrollY = nil
  appendNextChunk()
end

function appendNextChunk()
  if self.renderedRows >= self.totalRows then return end

  local startRow = self.renderedRows + 1
  local endRow = math.min(self.renderedRows + ROWS_PER_CHUNK, self.totalRows)

  for row = startRow, endRow do
    local rowWidget = widget.addListItem("itemScrollArea.rowList")
    local rowPrefix = "itemScrollArea.rowList." .. rowWidget

    for col = 1, 3 do
      local idx = (row - 1) * 3 + col
      local entry = self.filteredEntries[idx]
      local cardPrefix = rowPrefix .. ".card" .. tostring(col)

      if entry then
        local img = ensureEntryImage(entry)
        setCardVisible(cardPrefix, true)

        pcall(widget.setImage, cardPrefix .. "Placed", img)
        pcall(widget.setItemSlotItem, cardPrefix .. "Slot", { name = entry.id, count = 1 })
        widget.setText(cardPrefix .. "Name", entry.name or entry.id)
        widget.setText(cardPrefix .. "Mod", entry.mod or "")
        widget.setData(cardPrefix .. "Btn", entry)
      else
        setCardVisible(cardPrefix, false)
      end
    end
  end

  self.renderedRows = endRow
end

function update(dt)
  if self.searchDirty then
    self.searchTimer = self.searchTimer - dt
    if self.searchTimer <= 0 then
      self.searchDirty = false
      applyFilter(false)
    end
  end

  if self.renderedRows < self.totalRows then
    local offset = widget.getScrollOffset("itemScrollArea")
    if offset and offset[2] ~= self.lastScrollY then
      self.lastScrollY = offset[2]
      if offset[2] <= 120 then
        appendNextChunk()
      end
    end
  end
end

function filterGroup(id, data)
  self.currentCategory = data or "all"
  self.searchDirty = false
  applyFilter(false)
end

function onSearchChanged()
  self.searchQuery = widget.getText("searchInput") or ""
  self.searchDirty = true
  self.searchTimer = SEARCH_DEBOUNCE_SEC
end

function onSearchEnter()
  widget.blur("searchInput")
  if self.searchDirty then
    self.searchDirty = false
    applyFilter(false)
  end
end

function onClearSearch()
  widget.setText("searchInput", "")
  self.searchQuery = ""
  self.searchDirty = false
  widget.blur("searchInput")
  applyFilter(false)
end

local function recordRecentItem(itemId)
  for i = #self.recentIds, 1, -1 do
    if self.recentIds[i] == itemId then
      table.remove(self.recentIds, i)
    end
  end
  table.insert(self.recentIds, 1, itemId)
  while #self.recentIds > MAX_RECENT_ITEMS do
    table.remove(self.recentIds)
  end
  saveRecentIds(self.recentIds)
  if self.currentCategory == "recent" then
    applyFilter(true)
  end
end

function getMaxStackForItem(entry)
  if entry.maxStack ~= nil then
    return entry.maxStack
  end
  local ok, itemCfg = pcall(root.itemConfig, entry.id)
  if ok and itemCfg and itemCfg.config and tonumber(itemCfg.config.maxStack) then
    entry.maxStack = math.max(1, math.floor(tonumber(itemCfg.config.maxStack)))
  else
    entry.maxStack = self.defaultMaxStack
  end
  return entry.maxStack
end

function getSpawnCount(entry)
  local num = tonumber(widget.getText("countInput"))
  if not num or num <= 1 then
    return 1
  end
  return math.min(math.floor(num), getMaxStackForItem(entry))
end

function onCountChanged()
  local num = tonumber(widget.getText("countInput"))
  if num and num > self.defaultMaxStack then
    widget.setText("countInput", tostring(self.defaultMaxStack))
  end
end

function onCountEnter()
  widget.blur("countInput")
end

function onCardClick(widgetName, data)
  if not data or not data.id then return end
  local entry = self.entryById[data.id] or data
  local amount = getSpawnCount(entry)
  local ok, err = pcall(player.giveItem, { name = entry.id, count = amount })
  if ok then
    recordRecentItem(entry.id)
    widget.playSound("/sfx/interface/clickon_success.ogg")
  else
    sb.logWarn("[nyb_tnfcatalogue] Failed to spawn item '%s': %s", tostring(entry.id), tostring(err))
  end
end

local HELP_WIDGETS = { "helpBackdrop", "helpPanelBg", "helpTitle", "helpBody" }

function onToggleHelp()
  self.helpOpen = not self.helpOpen
  for _, name in ipairs(HELP_WIDGETS) do
    widget.setVisible(name, self.helpOpen)
  end
  widget.playSound("/sfx/interface/clickon_success.ogg")
end

function uninit() end
function null() end