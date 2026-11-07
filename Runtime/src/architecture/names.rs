//! EN3d: the names a person sees for the map's analyzers, by the adapter id a
//! publication's coverage records carry. `scripts/generate_analyzer_names.py`
//! writes the app's table (`Core/Sources/AtlasCore/ArchitectureAnalyzerNames.swift`)
//! from this one, and `verify.sh fast` checks it's current. A test checks every
//! id the runtime publishes has a name.

// Read by the generator and the tests, not by the runtime itself.
#[cfg_attr(not(test), allow(dead_code))]
pub const ANALYZER_NAMES: [(&str, &str); 28] = [
    ("atlas", "Noon"),
    ("binding", "Python settings"),
    ("cargo", "Cargo packages"),
    ("catalog", "Technology catalog"),
    ("cloudflare", "Cloudflare Workers"),
    ("compose", "Docker Compose"),
    ("docker_image", "Standalone Dockerfiles"),
    // An earlier version's id.
    ("dockerfile", "Dockerfiles"),
    ("express", "Express routes"),
    ("fastapi", "FastAPI"),
    ("fastify", "Fastify routes"),
    ("go_grpc", "Go gRPC calls"),
    ("gradle", "Gradle modules"),
    ("kubernetes", "Kubernetes"),
    ("maven", "Maven modules"),
    ("nextjs", "Next.js routes"),
    ("npm", "npm packages"),
    ("openapi_client", "API client calls"),
    ("process_launch", "Bundled programs"),
    ("python", "Python packages"),
    ("python_imports", "Python imports"),
    ("structure", "Folders"),
    ("supabase", "Supabase"),
    ("swift_references", "Swift type references"),
    ("swiftpm", "Swift packages"),
    // An earlier version's id.
    ("traefik", "Traefik routes"),
    ("web_imports", "JavaScript and TypeScript imports"),
    ("xcode", "Xcode projects"),
];
