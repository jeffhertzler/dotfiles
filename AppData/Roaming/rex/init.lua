-- Let the WSL Herdr client forward clipboard images to the remote host.
-- Keep Rex's Ctrl+Shift+V and Shift+Insert for ordinary text and local files.
rex.unbind("ctrl+v", "pane.paste")
