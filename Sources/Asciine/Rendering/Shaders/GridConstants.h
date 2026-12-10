#pragma once

// Function constant index for the shared cell-packing HDR/EDR experiment flag.
// Must match gridHDRCellsFunctionConstant in ShaderLibrary.swift (checked by
// ShaderConstantTests). Kernels that reach packRGB are built with this constant
// supplied (false = historical RGBA8 clamp/quantize).
#define GRID_HDR_CELLS_FUNCTION_CONSTANT 20