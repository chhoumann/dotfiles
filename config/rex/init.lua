local tools = {
    { command = "lazygit", key = "ctrl+l", bounds = { 0.05, 0.05, 0.9, 0.9 } },
    { command = "btop", key = "ctrl+e", bounds = { 0.1, 0.1, 0.8, 0.8 } },
}

for _, tool in ipairs(tools) do
    local name = "floating_" .. tool.command
    rex.action {
        name = name,
        title = "Open floating " .. tool.command,
        run = function(ctx)
            local source = assert(rex.session.describe_block { block_id = ctx.block_id })
            local process = assert(rex.block.call("com.superlogical.terminal", "process"))
            return assert(rex.session.new_layer {
                window_id = source.block.window_id,
                bounds = tool.bounds,
                layout = {
                    block = {
                        flavor = "com.superlogical.terminal.shell",
                        label = tool.command,
                        options = {
                            command = { tool.command },
                            cwd = process.foreground and process.foreground.cwd or process.home,
                        },
                    },
                },
                focus = true,
            })
        end,
    }
    rex.bind(tool.key, name)
end
