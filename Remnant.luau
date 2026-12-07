if not writefile then
    warn("❌ Executor не поддерживает writefile.")
    return
end

local FPS = 30
local RECORD_CAMERA = false
local DEC_ROT = 6
local DEC_POS = 5
local DEC_TIME = 3
local FOLDER = ""
local APP_NAME = "Remnant 1.0"
local RIG_REFRESH_SECONDS = 0.5

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local ROOT = "HumanoidRootPart"

local env = (getgenv and getgenv()) or _G
if env.RemnantCleanup then
    pcall(env.RemnantCleanup)
end

local function roundNumber(x, d)
    local m = 10 ^ d
    local r = math.floor(x * m + 0.5) / m
    if r == 0 then
        r = 0
    end
    return r
end

local function encodeRotation(cf, d)
    local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
    return {
        roundNumber(r00, d),
        roundNumber(r01, d),
        roundNumber(r02, d),
        roundNumber(r10, d),
        roundNumber(r11, d),
        roundNumber(r12, d),
        roundNumber(r20, d),
        roundNumber(r21, d),
        roundNumber(r22, d),
    }
end

local function encodeVector(v, d)
    return { roundNumber(v.X, d), roundNumber(v.Y, d), roundNumber(v.Z, d) }
end

local lastRigError = ""

local function buildRigContext(character, previous)
    local humanoid = character:FindFirstChildWhichIsA("Humanoid", true)
    local rootPart = character:IsA("BasePart") and character
        or character:FindFirstChild(ROOT, true)
        or (humanoid and humanoid.RootPart)
        or (character:IsA("Model") and character.PrimaryPart)
        or character:FindFirstChildWhichIsA("BasePart", true)
    if not rootPart or not rootPart:IsA("BasePart") then
        lastRigError = "no root part (HumanoidRootPart) in character"
        return nil
    end

    local links, jointCount = {}, 0
    local function add(p0, p1, c0, c1, kind, priority)
        if not p0 or not p1 or p0 == p1 then
            return
        end
        if not p0:IsDescendantOf(character) or not p1:IsDescendantOf(character) then
            return
        end
        jointCount = jointCount + 1
        links[p0], links[p1] = links[p0] or {}, links[p1] or {}
        table.insert(links[p0], { other = p1, cSelf = c0, cOther = c1, kind = kind, pri = priority })
        table.insert(links[p1], { other = p0, cSelf = c1, cOther = c0, kind = kind, pri = priority })
    end
    local function getAttachmentPart(attachment)
        if not attachment then
            return nil
        end
        local part = attachment:FindFirstAncestorWhichIsA("BasePart")
        if not part then
            return nil
        end
        return part, part.CFrame:ToObjectSpace(attachment.WorldCFrame)
    end
    for _, d in ipairs(character:GetDescendants()) do
        if d:IsA("Motor6D") or d:IsA("Weld") then
            add(d.Part0, d.Part1, d.C0, d.C1, d.ClassName, d:IsA("Motor6D") and 1 or 3)
        elseif d:IsA("AnimationConstraint") or d:IsA("RigidConstraint") then
            local p0, c0 = getAttachmentPart(d.Attachment0)
            local p1, c1 = getAttachmentPart(d.Attachment1)
            add(p0, p1, c0, c1, d.ClassName, d:IsA("AnimationConstraint") and 0 or 3)
        elseif d:IsA("WeldConstraint") and d.Part0 and d.Part1 then
            add(d.Part0, d.Part1, d.Part0.CFrame:ToObjectSpace(d.Part1.CFrame), CFrame.new(), d.ClassName, 4)
        end
    end

    local info = { [rootPart] = { cf = CFrame.new() } }
    local order, queue, head = { rootPart }, { rootPart }, 1
    while head <= #queue do
        local cur = queue[head]
        head = head + 1
        local list = links[cur]
        if list then
            table.sort(list, function(x, y)
                return x.pri < y.pri
            end)
            for _, l in ipairs(list) do
                if not info[l.other] then
                    info[l.other] = {
                        parent = cur,
                        kind = l.kind,
                        cp = l.cSelf,
                        cc = l.cOther,
                        cf = info[cur].cf * l.cSelf * l.cOther:Inverse(),
                    }
                    table.insert(queue, l.other)
                    table.insert(order, l.other)
                end
            end
        end
    end

    for _, node in ipairs(character:GetDescendants()) do
        if node:IsA("BasePart") and not info[node] then
            local relative = rootPart.CFrame:ToObjectSpace(node.CFrame)
            info[node] = { parent = rootPart, cp = relative, cc = CFrame.new(), cf = relative }
            table.insert(order, node)
        end
    end

    local rigType = humanoid and humanoid.RigType.Name or "Custom"

    local keys, used = {}, {}
    if previous then
        for part, key in pairs(previous.keys) do
            keys[part], used[key] = key, true
        end
    end
    for _, part in ipairs(order) do
        if not keys[part] then
            local key, suffix = part.Name, 1
            while used[key] do
                suffix = suffix + 1
                key = part.Name .. "#" .. suffix
            end
            used[key], keys[part] = true, key
        end
    end

    local rest, names, parts, cc, seen = {}, {}, {}, {}, {}
    for _, part in ipairs(order) do
        local name = keys[part]
        if not seen[name] then
            seen[name] = true
            local i = info[part]
            local joint, parentName = Vector3.zero, nil
            if part ~= rootPart then
                joint = (info[i.parent].cf * i.cp).Position
                parentName = keys[i.parent]
                cc[name] = i.cc
            end

            local bind = rootPart.CFrame:ToObjectSpace(part.CFrame)
            rest[name] = {
                name = part.Name,
                path = part:GetFullName(),
                parent = parentName,
                rot = encodeRotation(i.cf, 4),
                joint = encodeVector(joint, 3),
                sample_space = "part_world",
                size = encodeVector(part.Size, 5),
                jointType = i.kind,
                bind_rot = encodeRotation(bind, 6),
                bind_pos = encodeVector(bind.Position, 6),
            }
            parts[name] = part
            table.insert(names, name)
        end
    end

    for _, node in ipairs(character:GetDescendants()) do
        if node:IsA("Bone") then
            local key = keys[node]
            if not key then
                key = node.Name
                local suffix = 1
                while used[key] do
                    suffix = suffix + 1
                    key = node.Name .. "#" .. suffix
                end
                keys[node], used[key] = key, true
            end
            parts[key] = node
            table.insert(names, key)
        end
    end
    for _, key in ipairs(names) do
        local node = parts[key]
        if node:IsA("Bone") then
            local bind = rootPart.CFrame:ToObjectSpace(node.TransformedWorldCFrame)
            rest[key] = {
                name = node.Name,
                parent = keys[node.Parent],
                sample_space = "part_world",
                jointType = "Bone",
                rot = encodeRotation(bind, 6),
                joint = encodeVector(bind.Position, 6),
                bind_rot = encodeRotation(bind, 6),
                bind_pos = encodeVector(bind.Position, 6),
            }
        end
    end
    if #names < 1 then
        lastRigError = "too few connected parts (" .. #names .. ")"
        return nil
    end

    local disconnected = 0
    for part in pairs(links) do
        if not info[part] then
            disconnected = disconnected + 1
        end
    end
    local signature = table.concat(names, ", ")
    if not previous or signature ~= previous.signature then
        print(
            string.format(
                "[Replay rig] %s: %d joints, %d recorded parts: %s",
                character.Name,
                jointCount,
                #names,
                signature
            )
        )
        if disconnected > 0 then
            warn(string.format("[Replay rig] %d parts have no Motor6D/Weld path to root", disconnected))
        end
    end
    return {
        keys = keys,
        signature = signature,
        character = character,
        rigType = rigType,
        root = keys[rootPart],
        names = names,
        parts = parts,
        cc = cc,
        rest = rest,
    }
end

local function sampleRigParts(ctx)
    local out = {}
    for _, name in ipairs(ctx.names) do
        local part = ctx.parts[name]
        if part and part.Parent and (part == ctx.character or part:IsDescendantOf(ctx.character)) then
            local cf = part:IsA("Bone") and part.TransformedWorldCFrame or part.CFrame
            out[name] = {
                rot = encodeRotation(cf, DEC_ROT),
                pos = encodeVector(cf.Position, DEC_POS),
                pivot_pos = part:IsA("BasePart") and encodeVector(part:GetPivot().Position, DEC_POS) or nil,
            }
        end
    end
    return out
end

local gui = Instance.new("ScreenGui")
gui.Name = "Remnant"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
local ok = pcall(function()
    gui.Parent = gethui and gethui() or game:GetService("CoreGui")
end)
if not ok then
    gui.Parent = player:WaitForChild("PlayerGui")
end
local colors = {
    panel = Color3.fromRGB(21, 22, 24),
    surface = Color3.fromRGB(33, 34, 37),
    border = Color3.fromRGB(64, 65, 68),
    text = Color3.fromRGB(239, 239, 237),
    muted = Color3.fromRGB(150, 152, 157),
    active = Color3.fromRGB(227, 228, 224),
}
local connections = {}
local function connectSignal(signal, callback)
    local c = signal:Connect(callback)
    table.insert(connections, c)
    return c
end
local function roundCorners(object, radius)
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, radius)
    corner.Parent = object
end
local panel = Instance.new("Frame")
panel.Size = UDim2.fromOffset(304, 292)
panel.Position = UDim2.fromOffset(32, 88)
panel.BackgroundColor3 = colors.panel
panel.BackgroundTransparency = 0.06
panel.BorderSizePixel = 0
panel.Parent = gui
roundCorners(panel, 10)
local outline = Instance.new("UIStroke")
outline.Color = colors.border
outline.Transparency = 0.4
outline.Parent = panel
local function createControl(class, caption, x, y, width, height, parent)
    local o = Instance.new(class)
    o.Position = UDim2.fromOffset(x, y)
    o.Size = UDim2.fromOffset(width, height)
    o.BackgroundColor3 = colors.surface
    o.BorderSizePixel = 0
    o.TextColor3 = colors.text
    o.Font = Enum.Font.GothamMedium
    o.TextSize = 12
    o.Text = caption
    if class == "TextLabel" then
        o.BackgroundTransparency = 1
        o.TextXAlignment = Enum.TextXAlignment.Left
        o.TextColor3 = colors.muted
    else
        roundCorners(o, 5)
    end
    if class == "TextBox" then
        o.ClearTextOnFocus = false
    end
    if class == "TextButton" then
        o.AutoButtonColor = true
    end
    o.Parent = parent or panel
    return o
end
local header = createControl("TextButton", "", 0, 0, 254, 48)
header.BackgroundTransparency = 1
header.AutoButtonColor = false
local title = createControl("TextLabel", "Remnant", 16, 0, 140, 48, header)
title.TextSize = 16
title.TextColor3 = colors.text
createControl("TextLabel", "1.0", 144, 0, 42, 48, header)
local close = createControl("TextButton", "×", 264, 10, 26, 26)
close.BackgroundTransparency = 1
close.TextSize = 20
close.TextColor3 = colors.muted
local divider = Instance.new("Frame")
divider.Position = UDim2.fromOffset(16, 48)
divider.Size = UDim2.fromOffset(272, 1)
divider.BackgroundColor3 = colors.border
divider.BackgroundTransparency = 0.6
divider.BorderSizePixel = 0
divider.Parent = panel
createControl("TextLabel", "Capture rate", 16, 60, 160, 32)
local fpsBox = createControl("TextBox", "30", 208, 60, 44, 32)
createControl("TextLabel", "fps", 260, 60, 28, 32)
local mode = "me"
local origin = "START"
local firstPerson = false
local recording = false
local selectedPlayers, selectedObjects = {}, {}
local data, actors, started, nextSample
local modes = {}
local updateLayout
for i, entry in ipairs({ { "me", "Me" }, { "all", "Everyone" }, { "selected", "Selected" } }) do
    local id = entry[1]
    local b = createControl("TextButton", entry[2], 16 + (i - 1) * 92, 104, 88, 30)
    modes[id] = b
    connectSignal(b.MouseButton1Click, function()
        if recording then
            return
        end
        mode = id
        updateLayout()
    end)
end
createControl("TextLabel", "Position", 16, 144, 122, 28)
local originButton = createControl("TextButton", "At rig", 164, 144, 124, 28)
createControl("TextLabel", "First-person camera", 16, 180, 180, 28)
local cameraButton = createControl("TextButton", "Off", 240, 180, 48, 28)
local selectedArea = Instance.new("Frame")
selectedArea.Position = UDim2.fromOffset(16, 220)
selectedArea.Size = UDim2.fromOffset(272, 184)
selectedArea.BackgroundTransparency = 1
selectedArea.Parent = panel
local list = Instance.new("ScrollingFrame")
list.Size = UDim2.fromOffset(272, 102)
list.BackgroundColor3 = colors.surface
list.BackgroundTransparency = 0.5
list.BorderSizePixel = 0
list.ScrollBarThickness = 3
list.ScrollBarImageColor3 = colors.muted
list.AutomaticCanvasSize = Enum.AutomaticSize.Y
list.CanvasSize = UDim2.new()
list.Parent = selectedArea
roundCorners(list, 5)
local layout = Instance.new("UIListLayout")
layout.Padding = UDim.new(0, 2)
layout.Parent = list
local objectPath = createControl("TextBox", "", 0, 112, 224, 28, selectedArea)
objectPath.PlaceholderText = "Workspace.Rush"
objectPath.PlaceholderColor3 = colors.muted
objectPath.TextXAlignment = Enum.TextXAlignment.Left
local padding = Instance.new("UIPadding")
padding.PaddingLeft = UDim.new(0, 8)
padding.Parent = objectPath
local addObject = createControl("TextButton", "Add", 232, 112, 40, 28, selectedArea)
local pick = createControl("TextButton", "Pick in world", 0, 150, 272, 28, selectedArea)
local action = createControl("TextButton", "Record", 16, 224, 272, 34)
action.BackgroundColor3 = colors.active
action.TextColor3 = colors.panel
local status = createControl("TextLabel", "Ready", 16, 264, 272, 18)
status.TextSize = 11
status.TextTruncate = Enum.TextTruncate.AtEnd
local function setStatus(message)
    status.Text = message
end
updateLayout = function()
    local expanded = mode == "selected"
    selectedArea.Visible = expanded
    local extra = expanded and 194 or 0
    panel.Size = UDim2.fromOffset(304, 292 + extra)
    action.Position = UDim2.fromOffset(16, 224 + extra)
    status.Position = UDim2.fromOffset(16, 264 + extra)
    for id, b in pairs(modes) do
        b.BackgroundColor3 = id == mode and colors.active or colors.surface
        b.TextColor3 = id == mode and colors.panel or colors.muted
    end
    originButton.Text = origin == "START" and "At rig" or "World"
    cameraButton.Text = firstPerson and "On" or "Off"
    cameraButton.BackgroundColor3 = firstPerson and colors.active or colors.surface
    cameraButton.TextColor3 = firstPerson and colors.panel or colors.muted
    fpsBox.TextEditable = not recording
end
local function createTargetRow(caption, chosen, callback)
    local b = createControl("TextButton", (chosen and "●  " or "○  ") .. caption, 0, 0, 268, 28, list)
    b.BackgroundTransparency = 1
    b.TextXAlignment = Enum.TextXAlignment.Left
    b.TextColor3 = chosen and colors.text or colors.muted
    local pad = Instance.new("UIPadding")
    pad.PaddingLeft = UDim.new(0, 10)
    pad.Parent = b
    b.MouseButton1Click:Connect(callback)
end
local function refresh()
    for _, c in ipairs(list:GetChildren()) do
        if c:IsA("GuiObject") then
            c:Destroy()
        end
    end
    for _, p in ipairs(Players:GetPlayers()) do
        createTargetRow(p.Name, selectedPlayers[p.UserId], function()
            if recording then
                return
            end
            selectedPlayers[p.UserId] = not selectedPlayers[p.UserId]
            refresh()
        end)
    end
    for o in pairs(selectedObjects) do
        if o.Parent then
            createTargetRow(o.Name, true, function()
                if recording then
                    return
                end
                selectedObjects[o] = nil
                refresh()
            end)
        end
    end
end
connectSignal(originButton.MouseButton1Click, function()
    if recording then
        return
    end
    origin = origin == "START" and "WORLD" or "START"
    updateLayout()
end)
connectSignal(cameraButton.MouseButton1Click, function()
    if recording then
        return
    end
    firstPerson = not firstPerson
    updateLayout()
end)
local function resolveObjectPath(path)
    local remaining = path:match("^%s*(.-)%s*$")
    local root, tail = remaining:match("^(%a[%w_]*)(.*)$")
    local o
    if root == "game" then
        o = game
    elseif root == "workspace" or root == "Workspace" then
        o = workspace
    else
        o = workspace
        tail = remaining:sub(1, 1) == "[" and remaining or "." .. remaining
    end
    while tail and tail ~= "" do
        tail = tail:match("^%s*(.-)%s*$")
        local name, rest = tail:match("^%.([%w_]+)(.*)$")
        if not name then
            local quote
            quote, name, rest = tail:match("^%[%s*([\"'])(.-)%1%s*%](.*)$")
        end
        if not name then
            name, rest = tail:match("^%[%s*(%d+)%s*%](.*)$")
        end
        if not name then
            return nil
        end
        o = o:FindFirstChild(name)
        if not o then
            return nil
        end
        tail = rest
    end
    return o
end
connectSignal(addObject.MouseButton1Click, function()
    if recording then
        return
    end
    local o = resolveObjectPath(objectPath.Text)
    if o and o ~= workspace and (o:IsA("Model") or o:IsA("BasePart")) then
        selectedObjects[o] = true
        objectPath.Text = ""
        refresh()
        setStatus("Added " .. o.Name)
    else
        setStatus("Model or Part not found")
    end
end)
connectSignal(pick.MouseButton1Click, function()
    if recording then
        return
    end
    local picking = not gui:GetAttribute("Picking")
    gui:SetAttribute("Picking", picking)
    pick.Text = picking and "Cancel selection" or "Pick in world"
    setStatus(picking and "Click model · Shift to pick a part" or "Ready")
end)
local dragging, dragOrigin, panelOrigin, dragTouch
connectSignal(header.InputBegan, function(input)
    if
        input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch
    then
        dragging = true
        dragOrigin = input.Position
        panelOrigin = panel.Position
        dragTouch = input.UserInputType == Enum.UserInputType.Touch and input or nil
    end
end)
connectSignal(UserInputService.InputChanged, function(input)
    if not dragging then
        return
    end
    if input.UserInputType ~= Enum.UserInputType.MouseMovement and input ~= dragTouch then
        return
    end
    local delta = input.Position - dragOrigin
    local viewport = workspace.CurrentCamera.ViewportSize
    local x = math.clamp(panelOrigin.X.Offset + delta.X, 0, math.max(0, viewport.X - panel.AbsoluteSize.X))
    local y = math.clamp(panelOrigin.Y.Offset + delta.Y, 0, math.max(0, viewport.Y - 48))
    panel.Position = UDim2.fromOffset(x, y)
end)
connectSignal(UserInputService.InputEnded, function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input == dragTouch then
        dragging = false
    end
end)
connectSignal(UserInputService.InputBegan, function(input, processed)
    if
        processed
        or not gui:GetAttribute("Picking")
        or input.UserInputType ~= Enum.UserInputType.MouseButton1
    then
        return
    end
    local mouse = UserInputService:GetMouseLocation()
    local cam = workspace.CurrentCamera
    local ray = cam:ViewportPointToRay(mouse.X, mouse.Y)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local ignore = { cam }
    if player.Character then
        table.insert(ignore, player.Character)
    end
    params.FilterDescendantsInstances = ignore
    local hit = workspace:Raycast(ray.Origin, ray.Direction * 10000, params)
    if hit then
        local o = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) and hit.Instance
            or hit.Instance:FindFirstAncestorOfClass("Model")
            or hit.Instance
        selectedObjects[o] = true
        gui:SetAttribute("Picking", false)
        pick.Text = "Pick in world"
        setStatus("Added " .. o.Name)
        refresh()
    end
end)
local function saveRecording()
    recording = false
    action.Text = "Record"
    updateLayout()
    if not data or #data.frames == 0 then
        status.Text = "No samples recorded"
        return
    end
    data.metadata.duration = data.frames[#data.frames].t
    local encoded, json = pcall(function()
        return HttpService:JSONEncode(data)
    end)
    if not encoded then
        status.Text = "JSON error: " .. tostring(json)
        return
    end
    local file = "Remnant_" .. os.date("%Y%m%d_%H%M%S") .. ".json"
    local saved, err = pcall(writefile, file, json)
    status.Text = saved and ("Saved " .. file) or ("Save failed: " .. tostring(err))
end
connectSignal(action.MouseButton1Click, function()
    if recording then
        saveRecording()
        return
    end
    local fps = tonumber(fpsBox.Text)
    if not fps or fps ~= fps or fps < 1 or fps > 240 then
        status.Text = "Enter FPS from 1 to 240"
        return
    end
    FPS = fps
    data = {
        metadata = {
            format = 4,
            poseSpace = "part_world",
            recorder = "Remnant",
            version = "1.0",
            fps = fps,
            duration = 0,
            positionMode = origin,
            firstPerson = firstPerson,
        },
        actorOrder = {},
        actors = {},
        frames = {},
    }
    actors = {}
    started = os.clock()
    nextSample = 0
    recording = true
    action.Text = "Stop and save"
    gui:SetAttribute("Picking", false)
    pick.Text = "Pick in world"
    updateLayout()
end)
connectSignal(RunService.Heartbeat, function()
    if not recording then
        return
    end
    local t = os.clock() - started
    if t < nextSample then
        return
    end
    nextSample = t + 1 / FPS
    local targets = {}
    local players = Players:GetPlayers()
    table.sort(players, function(a, b)
        if a == b then
            return false
        end
        if a == player then
            return true
        end
        if b == player then
            return false
        end
        return a.UserId < b.UserId
    end)
    for _, p in ipairs(players) do
        if
            mode == "all"
            or (mode == "me" and p == player)
            or (mode == "selected" and selectedPlayers[p.UserId])
        then
            if p.Character then
                table.insert(targets, { object = p.Character, key = p.Name, kind = "player" })
            end
        end
    end
    if mode == "selected" then
        for o in pairs(selectedObjects) do
            if o.Parent then
                table.insert(targets, { object = o, key = "Object/" .. o:GetFullName(), kind = "object" })
            end
        end
    end
    local frame = { t = roundNumber(t, 6), actors = {} }
    for _, target in ipairs(targets) do
        local key, ch = target.key, target.object
        local a = actors[key]
        if not a or a.ctx.character ~= ch or t >= a.refresh then
            local ctx = buildRigContext(ch, a and a.ctx.character == ch and a.ctx or nil)
            if ctx then
                a = { ctx = ctx, refresh = t + RIG_REFRESH_SECONDS }
                actors[key] = a
                if not data.actors[key] then
                    local modelPivot = ch:GetPivot()
                    local initialParts = {}
                    for partName, node in pairs(ctx.parts) do
                        local partFrame = node:IsA("Bone") and node.TransformedWorldCFrame or node.CFrame
                        local partPivot = node:IsA("BasePart") and node:GetPivot() or partFrame
                        initialParts[partName] = {
                            pos = encodeVector(partFrame.Position, 6),
                            rot = encodeRotation(partFrame, 6),
                            pivot_pos = encodeVector(partPivot.Position, 6),
                            pivot_rot = encodeRotation(partPivot, 6),
                        }
                    end
                    table.insert(data.actorOrder, key)
                    data.actors[key] =
                        { rigType = ctx.rigType, root = ctx.root, rest = {}, kind = target.kind,
                            object = { name = ch.Name, class = ch.ClassName,
                                pos = encodeVector(modelPivot.Position, 6), rot = encodeRotation(modelPivot, 6),
                                parts = initialParts } }
                end
                for name, info in pairs(ctx.rest) do
                    if not data.actors[key].rest[name] then
                        data.actors[key].rest[name] = info
                    end
                end
            end
        end
        if a then
            frame.actors[key] = sampleRigParts(a.ctx)
            if firstPerson and (not data.metadata.cameraActor or data.metadata.cameraActor == key) then
                data.metadata.cameraActor = key
                local head = ch:FindFirstChild("Head", true)
                local node = head or a.ctx.parts[a.ctx.root]
                local cf = node:IsA("Bone") and node.TransformedWorldCFrame or node.CFrame
                frame.headCamera = {
                    actor = key,
                    pos = encodeVector(cf.Position, 5),
                    rot = encodeRotation(cf, 6),
                    size = node:IsA("BasePart") and encodeVector(node.Size, 5) or nil,
                }
            end
        end
    end
    if next(frame.actors) then
        table.insert(data.frames, frame)
    end
    status.Text = string.format("%.1f s / %d actors", t, #data.actorOrder)
end)
local function cleanupRecorder()
    if recording then
        saveRecording()
    end
    for _, c in ipairs(connections) do
        c:Disconnect()
    end
    gui:Destroy()
    env.RemnantCleanup = nil
end
connectSignal(close.MouseButton1Click, cleanupRecorder)
connectSignal(Players.PlayerAdded, refresh)
connectSignal(Players.PlayerRemoving, refresh)
env.RemnantCleanup = cleanupRecorder
refresh()

updateLayout()
