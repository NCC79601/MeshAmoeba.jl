"""
    AbstractMeshReader

Abstract supertype for mesh file format readers participating in YAML auto-discovery.
"""
abstract type AbstractMeshReader end

"""
    AbstractMeshWriter

Abstract supertype for mesh file format writers participating in YAML auto-discovery.
"""
abstract type AbstractMeshWriter end

"""
    AbstractCoordinateSystem

Abstract supertype for mesh coordinate systems (`"cartesian"`, `"cylindrical"`).
"""
abstract type AbstractCoordinateSystem end

"""
    AbstractPeriodicityConfig

Abstract supertype for per-zone periodicity specifications (`"none"`, `"rotational"`, `"translational"`).
"""
abstract type AbstractPeriodicityConfig end

"""
    AbstractDesignVariable

Abstract supertype for design-variable operators mapping reduced optimizer parameters
`alpha` to control-point or surface-node displacements.
"""
abstract type AbstractDesignVariable end

"""
    AbstractBoundaryConstraint

Abstract supertype for geometric boundary constraints applied to control-point
displacements or deformed surface coordinates.
"""
abstract type AbstractBoundaryConstraint end
