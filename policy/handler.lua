-- Pseudonymizes identifying values in the record that Konnect Analytics reads.
--
-- Konnect Analytics reads kong.log.serialize() at the start of the log phase,
-- before any policy's log handler. So this policy replaces the values at the
-- end of body_filter, and puts the real values back in its own log handler.
-- The log policies (File Log 9, HTTP Log 12, OpenTelemetry 14) run after the
-- restore, so external logs keep the real values.
local resty_str = require "resty.string"

local function pseudo(conf, v)
  if v == nil or v == ngx.null or v == "" then
    return v
  end
  return "p_" .. resty_str.to_hex(ngx.hmac_sha1(conf.salt, tostring(v))):sub(1, 16)
end

local function copy_rpc(rpc)
  local out = {}
  for i, r in ipairs(rpc) do
    local c = {}
    for k, v in pairs(r) do
      c[k] = v
    end
    out[i] = c
  end
  return out
end

-- kong.log.serialize() is not available in body_filter. The AI MCP Server
-- record is read from the pending serialize values instead (internal detail:
-- ngx.ctx.serialize_values, the list that kong.log.set_serialize_value fills).
local function current_mcp()
  local sv = ngx.ctx.serialize_values
  if type(sv) ~= "table" then
    return nil
  end
  for i = #sv, 1, -1 do
    if sv[i].key == "ai.mcp" then
      return sv[i].value
    end
  end
end

local function pseudonymize(conf)
  local saved = {}
  local set = kong.log.set_serialize_value

  local consumer = kong.client.get_consumer()
  if conf.consumer and type(consumer) == "table" then
    saved.consumer = { id = consumer.id, username = consumer.username, custom_id = consumer.custom_id }
    set("consumer.id", pseudo(conf, consumer.id))
    set("consumer.username", pseudo(conf, consumer.username))
    set("consumer.custom_id", pseudo(conf, consumer.custom_id))
  end

  local credential = kong.client.get_credential()
  if conf.consumer and type(credential) == "table" and credential.id then
    saved.authenticated_entity_id = credential.id
    set("authenticated_entity.id", pseudo(conf, credential.id))

    -- OIDC has no auth_type. The collector sends this flag as auth.id only
    -- when it equals authenticated_entity.id, so give it the same pseudonym.
    -- Only the analytics collector reads it (internal detail).
    local oidc = ngx.ctx.INSTRUMENTATION_OIDC_CREDENTIAL
    if oidc ~= nil and oidc == credential.id then
      saved.oidc_credential = oidc
      ngx.ctx.INSTRUMENTATION_OIDC_CREDENTIAL = pseudo(conf, oidc)
    end
  end

  if conf.client_ip then
    saved.client_ip = ngx.var.remote_addr
    set("client_ip", conf.client_ip_replacement)
  end

  local mcp = current_mcp()
  if type(mcp) == "table" then
    -- Save copies: serialize applies nested keys onto the same table object.
    saved.mcp_session_id = mcp.mcp_session_id
    saved.mcp_rpc = type(mcp.rpc) == "table" and copy_rpc(mcp.rpc) or nil
    saved.mcp = mcp
    if conf.mcp_mode == "drop" then
      set("ai.mcp", nil)
    elseif conf.mcp_mode == "pseudonymize" then
      set("ai.mcp.mcp_session_id", pseudo(conf, mcp.mcp_session_id))
      if type(mcp.rpc) == "table" then
        local rpc = copy_rpc(mcp.rpc)
        for _, r in ipairs(rpc) do
          r.tool_name = pseudo(conf, r.tool_name)
        end
        set("ai.mcp.rpc", rpc)
      end
    end
  end

  kong.ctx.plugin.saved = saved
end

local function restore()
  local saved = kong.ctx.plugin.saved
  if not saved then
    return
  end
  local set = kong.log.set_serialize_value
  if saved.consumer then
    set("consumer.id", saved.consumer.id)
    set("consumer.username", saved.consumer.username)
    set("consumer.custom_id", saved.consumer.custom_id)
  end
  if saved.authenticated_entity_id then
    set("authenticated_entity.id", saved.authenticated_entity_id)
  end
  if saved.oidc_credential then
    ngx.ctx.INSTRUMENTATION_OIDC_CREDENTIAL = saved.oidc_credential
  end
  if saved.client_ip then
    set("client_ip", saved.client_ip)
  end
  if saved.mcp then
    set("ai.mcp", saved.mcp)
    set("ai.mcp.mcp_session_id", saved.mcp_session_id)
    if saved.mcp_rpc then
      set("ai.mcp.rpc", saved.mcp_rpc)
    end
  end
end

return {
  -- body_filter: after the AI MCP Server (820) writes "ai.mcp".
  -- log: before the log policies (<= 14).
  PRIORITY = 500,
  VERSION = "0.2.0",
  body_filter = function(self, conf)
    if ngx.arg[2] and not kong.ctx.plugin.done then
      kong.ctx.plugin.done = true
      -- An error here must not break the response to the client.
      local ok, err = pcall(pseudonymize, conf)
      if not ok then
        kong.log.err("konnect-pseudonymizer: ", err)
      end
    end
  end,
  log = function(self, conf)
    if conf.restore_for_log_policies then
      restore()
    end
  end,
}
