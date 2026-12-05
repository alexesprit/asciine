extension ReefScene {
    var program: GridProgram { Self.shaders }
    private static let shaders = GridProgram(
        source: [
            gridShaderSource, reefRasterShaderSource, reefResolveShaderSource, reefGeometryShaderSource,
        ].joined(separator: "\n"))
}
