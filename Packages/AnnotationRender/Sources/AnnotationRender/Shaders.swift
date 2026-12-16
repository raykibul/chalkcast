/// Compiled at run time, because `swift build` does not compile .metal files.
let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct MeshUniforms {
        float2 canvasSize;   // points
        float2 offset;       // points
        float4 color;        // premultiplied
        float4 multiplier;   // factor for what is below, used by highlighter ink only
    };

    static float4 clipPosition(float2 point, float2 size) {
        return float4(point.x / size.x * 2 - 1, 1 - point.y / size.y * 2, 0, 1);
    }

    vertex float4 meshVertex(uint id [[vertex_id]],
                             const device packed_float2 *points [[buffer(0)]],
                             constant MeshUniforms &uniforms [[buffer(1)]]) {
        return clipPosition(float2(points[id]) + uniforms.offset, uniforms.canvasSize);
    }

    fragment float4 meshFragment(constant MeshUniforms &uniforms [[buffer(1)]]) {
        return uniforms.color;
    }

    fragment float4 emptyFragment() { return float4(0); }

    struct HighlightOutput {
        float4 color [[color(0), index(0)]];
        float4 multiplier [[color(0), index(1)]];
    };

    fragment HighlightOutput highlightFragment(constant MeshUniforms &uniforms [[buffer(1)]]) {
        return { uniforms.color, uniforms.multiplier };
    }

    struct ImageUniforms {
        float2 canvasSize;   // pixels
        float2 origin;       // pixels
        float2 size;         // pixels
        float opacity;
    };

    vertex float4 imageVertex(uint id [[vertex_id]], constant ImageUniforms &uniforms [[buffer(1)]]) {
        float2 corner = float2(id & 1, id >> 1);
        return clipPosition(uniforms.origin + corner * uniforms.size, uniforms.canvasSize);
    }

    // Images are placed on whole pixels, so they are read without any filtering.
    fragment float4 imageFragment(float4 position [[position]],
                                  texture2d<float> image [[texture(0)]],
                                  constant ImageUniforms &uniforms [[buffer(1)]]) {
        return image.read(uint2(position.xy - uniforms.origin)) * uniforms.opacity;
    }
    """
