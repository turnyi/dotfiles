local function setup(state)
  local downloads = os.getenv("HOME") .. "/Downloads"
  state.inDownloads = {}

  -- The documented "ind-sort" hook also fires for the `,` sort keys and would
  -- override them, so the order only changes when entering or leaving Downloads.
  ps.sub("cd", function()
    local tab = tostring(cx.active.id.value)
    local isDownloads = tostring(cx.active.current.cwd) == downloads
    if isDownloads == (state.inDownloads[tab] or false) then
      return
    end

    state.inDownloads[tab] = isDownloads
    if isDownloads then
      ya.emit("sort", { "mtime", reverse = true, dir_first = false })
    else
      ya.emit("sort", { "alphabetical", reverse = false, dir_first = true })
    end
  end)
end

return { setup = setup }
