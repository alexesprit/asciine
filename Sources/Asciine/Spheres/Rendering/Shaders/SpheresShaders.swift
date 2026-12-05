extension SpheresScene {
    var program: GridProgram { Self.shaders }
    static let shaders = GridProgram(libraryName: "Spheres")
}
