[
  layers: [
    a2ui: ["WardrikA2UI", "WardrikA2UI.*"]
  ],
  calls: [
    forbidden: [
      {["WardrikA2UI", "WardrikA2UI.*"],
       [
         "Application.get_env",
         "Application.fetch_env",
         "Application.fetch_env!",
         "Application.put_env",
         "Application.delete_env"
       ]}
    ]
  ],
  checks: [
    layer_coverage: [require_all_modules: true, forbid_multiple_matches: true]
  ]
]
