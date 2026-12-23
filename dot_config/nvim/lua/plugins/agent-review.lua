return {
  {
    "folke/which-key.nvim",
    opts = { spec = {
      { "<leader>r", group = "review", mode = { "n", "x" } },
      { "<leader>rg", group = "GitHub review" },
    } },
  },
  {
    dir = vim.fn.stdpath("config") .. "/local/agent-review.nvim",
    name = "agent-review.nvim",
    main = "agent_review",
    lazy = false,
    opts = {},
    keys = {
      { "<leader>rn", "<cmd>AgentReview github next<cr>", desc = "Next GitHub discussion" },
      { "<leader>rp", "<cmd>AgentReview github previous<cr>", desc = "Previous GitHub discussion" },
      { "<leader>rgo", "<cmd>AgentReview github open<cr>", desc = "Open current branch's PR" },
      { "<leader>rgr", "<cmd>AgentReview github refresh<cr>", desc = "Refresh cached PR" },
      { "<leader>rgl", "<cmd>AgentReview list --origin=github<cr>", desc = "List GitHub discussions" },
      { "<leader>rgp", "<cmd>AgentReview github report<cr>", desc = "Read Pi review report" },
      { "<leader>rgt", "<cmd>AgentReview github triage<cr>", desc = "Stage PR triage request for Pi" },
      { "<leader>rga", "<cmd>AgentReview list --origin=github --state=addressed<cr>", desc = "Addressed locally" },
      { "<leader>rgn", "<cmd>AgentReview list --origin=github --state=unaddressed<cr>", desc = "Not addressed locally" },
      {
        "<leader>rgc",
        function()
          if vim.fn.confirm("Clear the cached PR and Pi report for this review session?", "&Clear\n&Cancel", 2) == 1 then
            require("agent_review").github.clear_cache()
          end
        end,
        desc = "Clear cached PR",
      },
      {
        "<leader>ra",
        function()
          require("agent_review").annotation.add()
        end,
        desc = "Add review annotation",
      },
      {
        "<leader>ra",
        function()
          require("agent_review").annotation.add({ visual = true })
        end,
        mode = "x",
        desc = "Annotate selection",
      },
      {
        "<leader>rA",
        function()
          require("agent_review").annotation.add_old()
        end,
        desc = "Annotate deleted line",
      },
      {
        "<leader>rd",
        function()
          require("agent_review").annotation.remove()
        end,
        desc = "Remove review annotation",
      },
      {
        "<leader>rc",
        function()
          require("agent_review").session.clear()
        end,
        desc = "Clear review session",
      },
      {
        "<leader>re",
        function()
          require("agent_review").annotation.edit()
        end,
        desc = "Edit review annotation",
      },
      {
        "<leader>rl",
        function()
          require("agent_review").ui.annotations()
        end,
        desc = "List review annotations",
      },
      {
        "<leader>rs",
        function()
          require("agent_review").send()
        end,
        desc = "Send review annotations",
      },
    },
  },
}
