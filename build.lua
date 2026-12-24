-- Builds dist/factorio.ico from src/factorio-wheel.png.
-- Run from the repository root: lua5.5 build.lua

local INPUT = "src/factorio-wheel.png"
local OUTPUT = "dist/factorio.ico"
local SIZES = {
  16, 20, 24, 28, 30, 32, 36, 40, 42, 48, 56, 60, 64,
  72, 80, 84, 96, 100, 120, 125, 128, 144, 150, 192, 200, 256,
}

-- An image is { width =, height =, [1..width * height * 4] = RGBA bytes }.

---------------------------------------------------------------- Checksums

local crcTable = {}
for byte = 0, 255 do
  local crc = byte
  for _ = 1, 8 do
    crc = (crc >> 1) ~ ((crc & 1) * 0xEDB88320)
  end
  crcTable[byte] = crc
end

local function crc32(data)
  local crc = 0xFFFFFFFF
  for i = 1, #data do
    crc = (crc >> 8) ~ crcTable[(crc ~ data:byte(i)) & 0xFF]
  end
  return crc ~ 0xFFFFFFFF
end

local function adler32(bytes)
  local a, b = 1, 0
  for i = 1, #bytes do
    a = (a + bytes[i]) % 65521
    b = (b + a) % 65521
  end
  return b << 16 | a
end

-- Joins an array of byte values into a string.
local function toString(bytes)
  local parts = {}
  for i = 1, #bytes, 4096 do
    parts[#parts + 1] = string.char(table.unpack(bytes, i, math.min(i + 4095, #bytes)))
  end
  return table.concat(parts)
end

---------------------------------------------------------------- DEFLATE (RFC 1951)

local END_OF_BLOCK = 256
local CODE_LENGTH_ORDER = {
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
}

-- Base value and extra bit count of each length symbol (257-285) and distance
-- symbol (0-29).
local lengthBase, lengthExtra, distanceBase, distanceExtra = {}, {}, {}, {}
do
  local base = 3
  for symbol = 257, 284 do
    local extra = math.max(0, (symbol - 261) // 4)
    lengthBase[symbol], lengthExtra[symbol] = base, extra
    base = base + (1 << extra)
  end
  lengthBase[285], lengthExtra[285] = 258, 0

  base = 1
  for symbol = 0, 29 do
    local extra = math.max(0, symbol // 2 - 1)
    distanceBase[symbol], distanceExtra[symbol] = base, extra
    base = base + (1 << extra)
  end
end

-- Calls visit(symbol, length, code) for each canonical Huffman code.
local function eachCode(lengths, lastSymbol, visit)
  local code = 0
  for length = 1, 15 do
    for symbol = 0, lastSymbol do
      if lengths[symbol] == length then
        visit(symbol, length, code)
        code = code + 1
      end
    end
    code = code << 1
  end
end

-- Inflates a zlib stream into an array of bytes.
local function inflate(data)
  local method, flags = data:byte(1, 2)
  assert(method & 15 == 8 and (method << 8 | flags) % 31 == 0 and flags & 32 == 0,
    "Invalid zlib header")

  local position, buffer, available = 3, 0, 0

  local function readBits(count)
    while available < count do
      buffer = buffer | assert(data:byte(position), "Truncated DEFLATE data") << available
      position = position + 1
      available = available + 8
    end
    local value = buffer & ((1 << count) - 1)
    buffer = buffer >> count
    available = available - count
    return value
  end

  -- Symbols are keyed by their code with a leading 1 bit marking its length.
  local function buildDecoder(lengths, lastSymbol)
    local decoder = {}
    eachCode(lengths, lastSymbol, function(symbol, length, code)
      decoder[1 << length | code] = symbol
    end)
    return decoder
  end

  local function readSymbol(decoder)
    local key = 1
    repeat
      key = key << 1 | readBits(1)
      assert(key < 1 << 16, "Invalid Huffman code")
    until decoder[key]
    return decoder[key]
  end

  local function readDynamicCodes()
    local literalCount = readBits(5) + 257
    local distanceCount = readBits(5) + 1

    local codeLengths = {}
    for i = 1, readBits(4) + 4 do
      codeLengths[CODE_LENGTH_ORDER[i]] = readBits(3)
    end
    local decoder = buildDecoder(codeLengths, 18)

    local literalLengths, distanceLengths = {}, {}
    local index, previous = 0, 0
    while index < literalCount + distanceCount do
      local symbol, count = readSymbol(decoder), 1
      if symbol < 16 then
        previous = symbol
      elseif symbol == 16 then
        count = readBits(2) + 3
      else
        previous = 0
        count = symbol == 17 and readBits(3) + 3 or readBits(7) + 11
      end
      for _ = 1, count do
        if index < literalCount then
          literalLengths[index] = previous
        else
          distanceLengths[index - literalCount] = previous
        end
        index = index + 1
      end
    end

    return buildDecoder(literalLengths, literalCount - 1),
      buildDecoder(distanceLengths, distanceCount - 1)
  end

  local function fixedCodes()
    local literalLengths, distanceLengths = {}, {}
    for symbol = 0, 287 do
      literalLengths[symbol] = symbol < 144 and 8 or symbol < 256 and 9 or symbol < 280 and 7 or 8
    end
    for symbol = 0, 29 do
      distanceLengths[symbol] = 5
    end
    return buildDecoder(literalLengths, 287), buildDecoder(distanceLengths, 29)
  end

  local out = {}
  local final
  repeat
    final = readBits(1)
    local kind = readBits(2)
    assert(kind < 3, "Invalid DEFLATE block type")
    if kind == 0 then
      readBits(available % 8) -- Stored bytes start on a byte boundary.
      local length = readBits(16)
      assert(length ~ readBits(16) == 0xFFFF, "Invalid stored block length")
      for _ = 1, length do
        out[#out + 1] = readBits(8)
      end
    else
      local literals, distances
      if kind == 1 then
        literals, distances = fixedCodes()
      else
        literals, distances = readDynamicCodes()
      end
      while true do
        local symbol = readSymbol(literals)
        if symbol < END_OF_BLOCK then
          out[#out + 1] = symbol
        elseif symbol == END_OF_BLOCK then
          break
        else
          local length = lengthBase[symbol] + readBits(lengthExtra[symbol])
          symbol = readSymbol(distances)
          local distance = distanceBase[symbol] + readBits(distanceExtra[symbol])
          assert(distance <= #out, "Invalid DEFLATE distance")
          for _ = 1, length do
            out[#out + 1] = out[#out + 1 - distance]
          end
        end
      end
    end
  until final == 1

  -- Whole unread bytes left in the bit buffer belong to the checksum.
  position = position - available // 8
  assert(string.unpack(">I4", data, position) == adler32(out), "Adler-32 mismatch")
  return out
end

-- Returns Huffman code lengths for symbols 0..lastSymbol, none above maxLength.
local function huffmanLengths(frequencies, lastSymbol, maxLength)
  local lengths, nodes = {}, {}
  for symbol = 0, lastSymbol do
    lengths[symbol] = 0
    if frequencies[symbol] then
      nodes[#nodes + 1] = { weight = frequencies[symbol], symbol = symbol }
    end
  end
  table.sort(nodes, function(a, b)
    if a.weight ~= b.weight then return a.weight > b.weight end
    return a.symbol > b.symbol
  end)

  -- Merge the two lightest nodes, keeping the list sorted heaviest first.
  while #nodes > 1 do
    local left, right = table.remove(nodes), table.remove(nodes)
    local parent = { weight = left.weight + right.weight, left = left, right = right }
    local index = #nodes
    while index > 0 and nodes[index].weight < parent.weight do
      index = index - 1
    end
    table.insert(nodes, index + 1, parent)
  end

  local deepest = 0
  local function assign(node, depth)
    if node.symbol then
      lengths[node.symbol] = depth
      deepest = math.max(deepest, depth)
    else
      assign(node.left, depth + 1)
      assign(node.right, depth + 1)
    end
  end
  assign(nodes[1], 0)

  if deepest > maxLength then
    local flatter = {}
    for symbol, frequency in pairs(frequencies) do
      flatter[symbol] = (frequency + 1) // 2
    end
    return huffmanLengths(flatter, lastSymbol, maxLength)
  end
  return lengths
end

-- Compresses bytes into a zlib stream with one dynamic Huffman block. It only
-- matches runs of a repeated byte: on this noisy image, general matching costs
-- more bits than it saves.
local function deflate(bytes)
  local tokens, extras, frequencies = {}, {}, { [END_OF_BLOCK] = 1 }

  local function add(symbol, extra)
    tokens[#tokens + 1] = symbol
    extras[#tokens] = extra
    frequencies[symbol] = (frequencies[symbol] or 0) + 1
  end

  local i = 1
  while i <= #bytes do
    local length = 0
    while length < 258 and i > 1 and bytes[i + length] == bytes[i - 1] do
      length = length + 1
    end
    if length >= 3 then
      local symbol = 285
      while lengthBase[symbol] > length do
        symbol = symbol - 1
      end
      add(symbol, length - lengthBase[symbol])
      i = i + length
    else
      add(bytes[i])
      i = i + 1
    end
  end
  tokens[#tokens + 1] = END_OF_BLOCK

  local out, buffer, available = {}, 0, 0

  local function writeBits(value, count)
    buffer = buffer | value << available
    available = available + count
    while available >= 8 do
      out[#out + 1] = buffer & 0xFF
      buffer = buffer >> 8
      available = available - 8
    end
  end

  -- Huffman codes are stored starting from their most significant bit.
  local function buildEncoder(lengths, lastSymbol)
    local codes = {}
    eachCode(lengths, lastSymbol, function(symbol, length, code)
      local reversed = 0
      for _ = 1, length do
        reversed = reversed << 1 | code & 1
        code = code >> 1
      end
      codes[symbol] = reversed
    end)
    return codes
  end

  local literalLengths = huffmanLengths(frequencies, 285, 15)
  local allLengths = table.move(literalLengths, 0, 285, 1, {})
  allLengths[287] = 1 -- The only distance symbol, 0, means a distance of 1.

  -- Run-length encode the code lengths as { symbol, extra value, extra bits }.
  local lengthTokens, lengthFrequencies = {}, {}
  i = 1
  while i <= #allLengths do
    local value, run = allLengths[i], 1
    while allLengths[i + run] == value do
      run = run + 1
    end
    local token
    if value == 0 and run >= 11 then
      run = math.min(run, 138)
      token = { 18, run - 11, 7 }
    elseif value == 0 and run >= 3 then
      token = { 17, run - 3, 3 }
    elseif i > 1 and value == allLengths[i - 1] and run >= 3 then
      run = math.min(run, 6)
      token = { 16, run - 3, 2 }
    else
      run = 1
      token = { value, 0, 0 }
    end
    lengthTokens[#lengthTokens + 1] = token
    lengthFrequencies[token[1]] = (lengthFrequencies[token[1]] or 0) + 1
    i = i + run
  end

  writeBits(1, 1) -- Final block.
  writeBits(2, 2) -- Dynamic Huffman codes.
  writeBits(286 - 257, 5)
  writeBits(1 - 1, 5)
  writeBits(19 - 4, 4)
  local codeLengths = huffmanLengths(lengthFrequencies, 18, 7)
  for _, symbol in ipairs(CODE_LENGTH_ORDER) do
    writeBits(codeLengths[symbol], 3)
  end
  local codes = buildEncoder(codeLengths, 18)
  for _, token in ipairs(lengthTokens) do
    writeBits(codes[token[1]], codeLengths[token[1]])
    writeBits(token[2], token[3])
  end

  codes = buildEncoder(literalLengths, 285)
  for index, symbol in ipairs(tokens) do
    writeBits(codes[symbol], literalLengths[symbol])
    if symbol > END_OF_BLOCK then
      writeBits(extras[index], lengthExtra[symbol])
      writeBits(0, 1) -- Distance symbol 0.
    end
  end
  writeBits(0, 7) -- Flush the last partial byte.

  return "\x78\xDA" .. toString(out) .. string.pack(">I4", adler32(bytes))
end

---------------------------------------------------------------- PNG

local PNG_SIGNATURE = "\x89PNG\r\n\x1A\n"
local PNG_HEADER = ">I4I4BBBBB" -- Width, height, depth, colour, method, filter, interlace.

-- Predicts a byte from its left, upper and upper-left neighbours.
local predictors = {
  [0] = function() return 0 end,
  function(left) return left end,
  function(_, up) return up end,
  function(left, up) return (left + up) // 2 end,
  function(left, up, corner)
    local estimate = left + up - corner
    local toLeft = math.abs(estimate - left)
    local toUp = math.abs(estimate - up)
    local toCorner = math.abs(estimate - corner)
    if toLeft <= toUp and toLeft <= toCorner then return left end
    return toUp <= toCorner and up or corner
  end,
}

local function neighbours(image, row, column)
  local stride = image.width * 4
  local index = row * stride + column
  local left = column > 4 and image[index - 4] or 0
  local up = row > 0 and image[index - stride] or 0
  local corner = column > 4 and row > 0 and image[index - stride - 4] or 0
  return left, up, corner
end

local function decodePng(data)
  assert(data:sub(1, 8) == PNG_SIGNATURE, "Not a PNG file")
  local image, compressed = nil, {}
  local position, kind = 9, nil
  repeat
    local length
    length, kind = string.unpack(">I4c4", data, position)
    local body = data:sub(position + 8, position + 7 + length)
    local crc = string.unpack(">I4", data, position + 8 + length)
    assert(crc == crc32(kind .. body), "CRC mismatch in " .. kind)
    position = position + 12 + length

    if kind == "IHDR" then
      local width, height, depth, colour, _, _, interlace = string.unpack(PNG_HEADER, body)
      assert(depth == 8 and colour == 6 and interlace == 0,
        "Only 8-bit, non-interlaced RGBA images are supported")
      image = { width = width, height = height }
    elseif kind == "IDAT" then
      compressed[#compressed + 1] = body
    end
  until kind == "IEND"

  local bytes = inflate(table.concat(compressed))
  local stride = image.width * 4
  assert(#bytes == image.height * (stride + 1), "Wrong amount of image data")
  for row = 0, image.height - 1 do
    local start = row * (stride + 1) + 1
    local predict = assert(predictors[bytes[start]], "Unknown PNG filter")
    for column = 1, stride do
      image[row * stride + column] =
        (bytes[start + column] + predict(neighbours(image, row, column))) & 0xFF
    end
  end
  return image
end

local function encodePng(image)
  local stride = image.width * 4
  local bytes = {}
  for row = 0, image.height - 1 do
    -- Use the filter whose output is closest to zero.
    local best, bestCost, bestFilter
    for filter = 0, 4 do
      local predict, candidate, cost = predictors[filter], {}, 0
      for column = 1, stride do
        local value = (image[row * stride + column]
          - predict(neighbours(image, row, column))) & 0xFF
        candidate[column] = value
        cost = cost + math.min(value, 256 - value)
      end
      if not best or cost < bestCost then
        best, bestCost, bestFilter = candidate, cost, filter
      end
    end
    bytes[#bytes + 1] = bestFilter
    table.move(best, 1, stride, #bytes + 1, bytes)
  end

  local function chunk(kind, body)
    return string.pack(">I4", #body) .. kind .. body .. string.pack(">I4", crc32(kind .. body))
  end
  return PNG_SIGNATURE
    .. chunk("IHDR", string.pack(PNG_HEADER, image.width, image.height, 8, 6, 0, 0, 0))
    .. chunk("IDAT", deflate(bytes))
    .. chunk("IEND", "")
end

---------------------------------------------------------------- Resizing

-- The resize follows the fixed-point arithmetic of libvips, so the pixels are
-- identical to those Sharp produces with its Lanczos3 kernel.

local function lanczos3(x)
  if x == 0 then return 1 end
  if math.abs(x) >= 3 then return 0 end
  local angle = math.pi * x
  return 3 * math.sin(angle) * math.sin(angle / 3) / (angle * angle)
end

-- Resamples one axis. taps(i) returns the first source position and the weights
-- for output position i; finish turns a weighted sum into a byte.
local function resample(image, vertical, length, taps, finish)
  local width, height = image.width, image.height
  local out = { width = vertical and width or length, height = vertical and length or height }
  local step = vertical and width * 4 or 4
  local lineStep = vertical and 4 or width * 4
  local outStep = vertical and out.width * 4 or 4
  local outLineStep = vertical and 4 or out.width * 4
  local last = (vertical and height or width) - 1

  for i = 0, length - 1 do
    local first, weights = taps(i)
    local offsets = {}
    for tap = 1, #weights do
      offsets[tap] = math.max(0, math.min(last, first + tap - 1)) * step
    end
    for line = 0, (vertical and width or height) - 1 do
      for channel = 1, 4 do
        local base, sum = line * lineStep + channel, 0
        for tap = 1, #weights do
          sum = sum + image[base + offsets[tap]] * weights[tap]
        end
        out[i * outStep + line * outLineStep + channel] = finish(sum)
      end
    end
  end
  return out
end

local function resizeAxis(image, vertical, size)
  local length = vertical and image.height or image.width
  local scale = length / size

  -- Average whole boxes of pixels first when shrinking a lot.
  local box = math.max(1, math.floor(scale / 2))
  if box > 1 then
    local ones = {}
    for i = 1, box do ones[i] = 1 end
    local multiplier = (1 << 32) // (256 * box)
    image = resample(image, vertical, (length + box - 1) // box,
      function(i) return i * box, ones end,
      function(sum) return (sum + box // 2) * multiplier >> 24 end)
    scale = scale / box
  end

  -- Lanczos3 weights in 1/4096 units for 65 sub-pixel phases.
  local count = 2 * math.floor(3 * scale + 0.5) + 1
  local phases = {}
  for phase = 0, 64 do
    local weights, total = {}, 0
    local centre = phase / 64 + count / 2 - 1
    for tap = 1, count do
      weights[tap] = lanczos3((tap - 1 - centre) / scale)
      total = total + weights[tap]
    end
    for tap = 1, count do
      local weight = weights[tap] / total * 4096
      weights[tap] = weight < 0 and math.ceil(weight) or math.floor(weight)
    end
    phases[phase] = weights
  end

  return resample(image, vertical, size,
    function(i)
      local x = (i + 0.5) * scale
      local phase = ((math.floor(x * 128) & 127) + 1) >> 1
      return math.floor(x) - count // 2, phases[phase]
    end,
    function(sum) return math.max(0, math.min(255, (sum + 2048) // 4096)) end)
end

-- Colours are multiplied by alpha while resizing, so that transparent pixels do
-- not bleed into the edges.
local function premultiply(image)
  local out = { width = image.width, height = image.height }
  for i = 1, #image, 4 do
    local alpha = image[i + 3]
    for channel = i, i + 2 do
      out[channel] = image[channel] * alpha // 255
    end
    out[i + 3] = alpha
  end
  return out
end

-- Rounds to single precision, which libvips uses here.
local function float32(x)
  return (string.unpack("f", string.pack("f", x)))
end

local function unpremultiply(image)
  local out = { width = image.width, height = image.height }
  for i = 1, #image, 4 do
    local alpha = image[i + 3]
    local factor = alpha == 0 and 0 or float32(255 / alpha)
    for channel = i, i + 2 do
      out[channel] = math.min(255, math.floor(float32(factor * image[channel])))
    end
    out[i + 3] = alpha
  end
  return out
end

---------------------------------------------------------------- ICO

local function buildIco(pngs)
  local offset = 6 + 16 * #pngs
  local directory = { string.pack("<I2I2I2", 0, 1, #pngs) } -- Type 1 is an icon.
  for i, png in ipairs(pngs) do
    local size = SIZES[i] & 0xFF -- 256 is stored as 0.
    -- Width, height, colour count, reserved, planes, bits per pixel, length, offset.
    directory[#directory + 1] =
      string.pack("<BBBBI2I2I4I4", size, size, 0, 0, 1, 32, #png, offset)
    offset = offset + #png
  end
  return table.concat(directory) .. table.concat(pngs)
end

---------------------------------------------------------------- Build

local file = assert(io.open(INPUT, "rb"))
local source = premultiply(decodePng(file:read("a")))
file:close()

local pngs = {}
for i, size in ipairs(SIZES) do
  local image = unpremultiply(resizeAxis(resizeAxis(source, true, size), false, size))
  local png = encodePng(image)

  local decoded = decodePng(png)
  assert(#decoded == #image, "The encoded PNG has the wrong size")
  for index = 1, #image do
    assert(decoded[index] == image[index], "The encoded PNG does not match its pixels")
  end

  pngs[i] = png
  print(("%dx%d: %d bytes"):format(size, size, #png))
end

local ico = buildIco(pngs)
file = io.open(OUTPUT, "wb")
if not file then
  os.execute("mkdir dist")
  file = assert(io.open(OUTPUT, "wb"))
end
assert(file:write(ico))
assert(file:close())
print(("Created %s (%d bytes)."):format(OUTPUT, #ico))
