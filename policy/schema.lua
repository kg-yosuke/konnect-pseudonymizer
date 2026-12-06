return {
  name = "konnect-pseudonymizer",
  fields = {
    { config = {
        type = "record",
        fields = {
          { salt = { type = "string", required = true, referenceable = true } },
          { consumer = { type = "boolean", default = true } },
          { client_ip = { type = "boolean", default = true } },
          { client_ip_replacement = { type = "string", default = "0.0.0.0" } },
          { mcp_mode = { type = "string", default = "pseudonymize",
                         one_of = { "keep", "pseudonymize", "drop" } } },
          { restore_for_log_policies = { type = "boolean", default = true } },
        },
    } },
  },
}
