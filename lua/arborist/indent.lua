--- Minimal tree-sitter indentation evaluator.
--- Core algorithm derived from nvim-treesitter (Apache 2.0).

local M = {}

function M.indentexpr()
  local lnum, bufnr = vim.v.lnum, vim.api.nvim_get_current_buf()
  local ok, parser = pcall(vim.treesitter.get_parser, bufnr)
  if not ok or not parser then return -1 end
  if not pcall(parser.parse, parser, { vim.fn.line("w0") - 1, vim.fn.line("w$") }) then return -1 end
  local tree = parser:trees()[1]
  if not tree then return -1 end
  local root = tree:root()
  local qs = require("arborist.query_safe")
  local lang = parser:lang()
  local query = qs.safe_get(lang, "indents")
  if not query then return -1 end

  -- Build node-id -> capture names, keeping each capture's query metadata
  -- (e.g. (#set! indent.immediate 1)) for the indent.begin checks below.
  local cap = {} ---@type table<integer, table<string, table|true>>
  for id, node, meta in qs.safe_iter_captures(query, lang, "indents", root, bufnr) do
    local name = query.captures[id]
    if name:sub(1, 1) ~= "_" then
      local nid = node:id()
      if not cap[nid] then cap[nid] = {} end
      cap[nid][name] = meta or true
    end
  end

  -- No captures matched — fall back to Vim's autoindent
  if not next(cap) then return -1 end

  -- Reference node: last node on prev non-blank line (blank) or first node (non-blank)
  local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
  local node ---@type TSNode?
  if line:find("^%s*$") then
    local prev = vim.fn.prevnonblank(lnum)
    if prev == 0 then return 0 end
    local pl = vim.api.nvim_buf_get_lines(bufnr, prev - 1, prev, false)[1] or ""
    local _, ic = pl:find("^%s*")
    local ec = ic + #vim.trim(pl) - 1
    node = root:descendant_for_range(prev - 1, ec, prev - 1, ec)
    if node and (cap[node:id()] or {})["indent.end"] then
      node = root:descendant_for_range(lnum - 1, 0, lnum - 1, 0)
    end
  else
    local _, col = line:find("^%s*")
    node = root:descendant_for_range(lnum - 1, col, lnum - 1, col + 1)
  end

  -- Walk ancestors, accumulate indent
  local indent, sw, seen = 0, vim.fn.shiftwidth(), {}
  local saw_begin = false
  while node do
    local srow, _, erow = node:range()
    local c = cap[node:id()]
    if c and not seen[srow] then
      local did = false
      if c["indent.branch"] and srow == lnum - 1 then indent = indent - sw; did = true end
      if c["indent.dedent"] and srow ~= lnum - 1 then indent = indent - sw; did = true end
      local is_in_err = node:parent() and node:parent():has_error()
      local begin_meta = type(c["indent.begin"]) == "table" and c["indent.begin"] or nil
      local immediate = begin_meta and begin_meta["indent.immediate"]
      local same_line = begin_meta and begin_meta["indent.start_at_same_line"]
      if c["indent.begin"] and (srow ~= erow or is_in_err or immediate) and (srow ~= lnum - 1 or same_line) then
        indent = indent + sw; did = true; saw_begin = true
      end
      if did then seen[srow] = true end
    end
    node = node:parent()
  end

  -- A tree-sitter parse of a half-typed block cannot answer this question: the
  -- opener (do_block/method/if/...) sits inside ERROR nodes, so no
  -- @indent.begin is found anywhere up the chain and a bare 0 here would flush
  -- the line to column 0 — losing an indent the user already had.
  -- Returning -1 keeps whatever 'indentexpr' from the filetype indent script
  -- or 'autoindent' produced instead of guessing.
  if indent == 0 and not saw_begin then return -1 end

  return indent
end

return M
