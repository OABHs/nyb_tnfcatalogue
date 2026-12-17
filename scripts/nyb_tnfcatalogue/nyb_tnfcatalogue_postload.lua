local function stripColorCodes(str)
  if type(str) ~= "string" then return "" end
  return str:gsub("%^[^;]+;", "")
end

local function shortenText(str, maxLen)
  if type(str) ~= "string" then return "" end
  if utf8 and utf8.len and utf8.offset then
    local len = utf8.len(str)
    if len then
      if len <= maxLen then return str end
      local bytePos = utf8.offset(str, maxLen - 1)
      if bytePos then
        return str:sub(1, bytePos - 1) .. ".."
      end
    end
  end
  if #str <= maxLen then return str end
  return str:sub(1, maxLen - 2) .. ".."
end

local function buildSearchIndex(name, id, modName, category, colonyTags)
  local parts = { name:lower(), id:lower(), modName:lower() }
  if type(category) == "string" and category ~= "" then
    table.insert(parts, category:lower())
  end
  if type(colonyTags) == "table" then
    for _, tag in ipairs(colonyTags) do
      if type(tag) == "string" and tag ~= "" then
        table.insert(parts, tag:lower())
      end
    end
  end
  return table.concat(parts, " ")
end

local function extractObjectImageHints(cfg)
  local hints = {}
  if type(cfg.orientations) == "table" then
    for _, ori in ipairs(cfg.orientations) do
      if type(ori) == "table" then
        local rawImg = ori.dualImage or ori.image
        if type(rawImg) == "string" and rawImg ~= "" then
          table.insert(hints, rawImg)
        elseif type(ori.imageLayers) == "table" then
          local deferred = {}
          for _, layer in ipairs(ori.imageLayers) do
            if type(layer) == "table" and type(layer.image) == "string" and layer.image ~= "" then
              local lowerImg = layer.image:lower()
              if lowerImg:find("shadow") or lowerImg:find("lit") then
                table.insert(deferred, layer.image)
              else
                table.insert(hints, layer.image)
              end
            end
          end
          for _, d in ipairs(deferred) do
            table.insert(hints, d)
          end
        end
      end
    end
  end
  if #hints == 0 then hints = nil end
  local icon = type(cfg.inventoryIcon) == "string" and cfg.inventoryIcon or nil
  return hints, icon
end

local sourceNameMap = {}
local okSrc, sources = pcall(assets.sourcePaths, true)
if okSrc and type(sources) == "table" then
  for srcPath, meta in pairs(sources) do
    if srcPath:lower():find("packed%.pak") then
      sourceNameMap[srcPath] = "Vanilla"
    elseif type(meta) == "table" and (type(meta.friendlyName) == "string" or type(meta.name) == "string") then
      sourceNameMap[srcPath] = stripColorCodes(meta.friendlyName or meta.name)
    else
      local fallbackName = srcPath:match("([^/\\]+)$") or "Unknown Mod"
      sourceNameMap[srcPath] = fallbackName:gsub("%.pak$", "")
    end
  end
end

local function getModName(assetPath)
  local ok, srcPath = pcall(assets.origin, assetPath)
  return (ok and srcPath and sourceNameMap[srcPath]) or "Vanilla"
end

local matItemIds = {}
for _, mPath in ipairs(assets.byExtension("matitem") or {}) do
  local okM, mCfg = pcall(assets.json, mPath)
  if okM and type(mCfg) == "table" and type(mCfg.itemName) == "string" and mCfg.itemName ~= "" and mCfg.materialId then
    matItemIds[mCfg.itemName] = mCfg.materialId
  end
end

local entries = {}
local seenObjects = {}
local seenMaterials = {}

for _, path in ipairs(assets.byExtension("object") or {}) do
  local ok, cfg = pcall(assets.json, path)
  if ok and type(cfg) == "table"
    and cfg.scenery ~= true
    and type(cfg.objectName) == "string" and cfg.objectName ~= ""
    and not seenObjects[cfg.objectName] then
    seenObjects[cfg.objectName] = true
    local rawName = type(cfg.shortdescription) == "string" and cfg.shortdescription or cfg.objectName
    local cleanName = stripColorCodes(rawName):match("^%s*(.-)%s*$") or ""
    if cleanName == "" then cleanName = cfg.objectName end
    if cleanName ~= "..." then
      local modFull = getModName(path)
      local imgHints, iconHint = extractObjectImageHints(cfg)
      table.insert(entries, {
        kind = "object",
        id = cfg.objectName,
        path = path,
        name = shortenText(cleanName, 37),
        mod = shortenText(modFull, 35),
        search = buildSearchIndex(cleanName, cfg.objectName, modFull, cfg.category, cfg.colonyTags),
        imgHints = imgHints,
        iconHint = iconHint
      })
    end
  end
end

for _, path in ipairs(assets.byExtension("material") or {}) do
  local ok, cfg = pcall(assets.json, path)
  if ok and type(cfg) == "table"
    and type(cfg.materialName) == "string" and cfg.materialName ~= ""
    and type(cfg.itemDrop) == "string" and cfg.itemDrop ~= ""
    and cfg.materialId
    and matItemIds[cfg.itemDrop] == cfg.materialId
    and not seenMaterials[cfg.itemDrop] then
    seenMaterials[cfg.itemDrop] = true
    local rawName = type(cfg.shortdescription) == "string" and cfg.shortdescription or cfg.materialName
    local cleanName = stripColorCodes(rawName):match("^%s*(.-)%s*$") or ""
    if cleanName == "" then cleanName = cfg.itemDrop end
    if cleanName ~= "..." then
      local modFull = getModName(path)
      local idIndex = (cfg.materialName == cfg.itemDrop) and cfg.itemDrop or (cfg.materialName .. " " .. cfg.itemDrop)
      local tex = cfg.renderParameters and type(cfg.renderParameters.texture) == "string" and cfg.renderParameters.texture or nil
      local tpl = type(cfg.renderTemplate) == "string" and cfg.renderTemplate or nil
      table.insert(entries, {
        kind = "tile",
        id = cfg.itemDrop,
        path = path,
        name = shortenText(cleanName, 37),
        mod = shortenText(modFull, 35),
        search = buildSearchIndex(cleanName, idIndex, modFull, cfg.category, nil),
        tex = tex,
        tpl = tpl
      })
    end
  end
end

table.sort(entries, function(a, b)
  return a.name:lower() < b.name:lower()
end)

assets.add("/nyb_tnfcatalogue_cache.json", entries)