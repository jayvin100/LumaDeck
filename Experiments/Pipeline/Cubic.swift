import Foundation
import Metal

/// Lab-only single pass. Clip at the exact same viewport as the neural renderer.
struct Cubic {
    let state: MTLRenderPipelineState
    init(device: MTLDevice) throws {
        guard let base = Bundle.main.url(forResource: "Video", withExtension: "metal"),
              let path = Bundle.main.url(forResource: "Cubic", withExtension: "metal")
        else { stop("Missing shader for cubic experiment") }
        let source = try String(contentsOf: base, encoding: .utf8) + "\n" + String(contentsOf: path, encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        let render = MTLRenderPipelineDescriptor()
        render.vertexFunction = library.makeFunction(name: "videoVertex")
        render.fragmentFunction = library.makeFunction(name: "cubicFragment")
        render.colorAttachments[0].pixelFormat = .rgba16Float
        state = try device.makeRenderPipelineState(descriptor: render)
    }

    func encode(planes: VideoPlanes, color: VideoColor, target: MTLTexture, command: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        pass.colorAttachments[0].storeAction = .store
        guard let draw = command.makeRenderCommandEncoder(descriptor: pass) else { stop("No cubic pass") }
        draw.setRenderPipelineState(state)
        let viewport = VideoCompositor.viewport(width: planes.luma.width, height: planes.luma.height,
                                                targetWidth: target.width, targetHeight: target.height)
        draw.setViewport(viewport)
        draw.setScissorRect(MTLScissorRect(x: Int(viewport.originX), y: Int(viewport.originY),
                                           width: Int(viewport.width), height: Int(viewport.height)))
        draw.setFragmentTexture(planes.luma, index: 0)
        draw.setFragmentTexture(planes.chroma, index: 1)
        var u = color.uniforms
        draw.setFragmentBytes(&u, length: MemoryLayout<ColorUniforms>.stride, index: 0)
        draw.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        draw.endEncoding()
    }
}
