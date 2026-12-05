extension ReefScene {
    var program: GridProgram { Self.shaders }
    private static let shaders = GridProgram(libraryName: "Reef")
}
