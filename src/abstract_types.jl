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
