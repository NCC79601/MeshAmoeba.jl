using Test
using LinearAlgebra: dot, norm
using StaticArrays: SVector
using MeshAmoeba

@testset "Reference Geometry DAG & Registry" begin
    @testset "Primitives & Dependent Construction" begin
        p0 = RefPoint("origin", SVector(0.0, 0.0, 0.0))
        p1 = RefPoint("px", SVector(2.0, 0.0, 0.0))
        p2 = RefPoint("py", SVector(0.0, 3.0, 0.0))
        ax = RefAxis("x_axis", p0, p1)
        @test ax.direction ≈ SVector(1.0, 0.0, 0.0)
        @test ax.dependencies == ["origin", "px"]

        pl_from_axis = RefPlane("yz_plane", p0, ax)
        @test pl_from_axis.normal ≈ SVector(1.0, 0.0, 0.0)
        @test pl_from_axis.dependencies == ["origin", "x_axis"]

        pl_from_pts = RefPlane("xy_plane", p0, p1, p2)
        @test pl_from_pts.normal ≈ SVector(0.0, 0.0, 1.0)
        @test pl_from_pts.dependencies == ["origin", "px", "py"]

        poly = [SVector(0.0, 0.0, 0.0), SVector(1.0, 0.2, 0.0), SVector(2.0, 0.5, 0.0)]
        rc = RefCurve("spine", poly; dependencies = ["origin"])
        @test length(rc.curve) == 3

        reg = RefGeometryRegistry()
        # Register out of dependency order to verify topological sorting.
        register_ref!(reg, pl_from_axis)
        register_ref!(reg, ax)
        register_ref!(reg, rc)
        register_ref!(reg, p2)
        register_ref!(reg, p1)
        register_ref!(reg, p0)

        @test get_ref(reg, "x_axis") === ax
        order = resolve_ref_order(reg)
        @test findfirst(==("origin"), order) < findfirst(==("x_axis"), order)
        @test findfirst(==("px"), order) < findfirst(==("x_axis"), order)
        @test findfirst(==("x_axis"), order) < findfirst(==("yz_plane"), order)
    end

    @testset "Validation, Missing Dependencies & Cycle Detection" begin
        @test_throws ArgumentError RefPoint("", SVector(0.0, 0.0, 0.0))
        @test_throws ArgumentError RefAxis("bad", SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 0.0))
        @test_throws ArgumentError RefPlane(
            "bad", SVector(0.0, 0.0, 0.0), SVector(0.0, 0.0, 0.0)
        )
        p0 = RefPoint("a", SVector(0.0, 0.0, 0.0))
        p1 = RefPoint("b", SVector(1.0, 0.0, 0.0))
        p2 = RefPoint("c", SVector(2.0, 0.0, 0.0))
        @test_throws ArgumentError RefPlane("collinear", p0, p1, p2)
        @test_throws ArgumentError RefCurve("short", [SVector(0.0, 0.0, 0.0)])

        reg = RefGeometryRegistry()
        register_ref!(reg, p0)
        @test_throws ArgumentError register_ref!(reg, p0) # duplicate
        @test_throws ArgumentError register_ref!(
            reg, RefPoint("self", SVector(0.0, 0.0, 0.0); dependencies = ["self"])
        )

        reg_miss = RefGeometryRegistry()
        register_ref!(
            reg_miss, RefPoint("child", SVector(0.0, 0.0, 0.0); dependencies = ["ghost"])
        )
        @test_throws ArgumentError resolve_ref_order(reg_miss)

        reg_cyc = RefGeometryRegistry()
        register_ref!(
            reg_cyc, RefPoint("n1", SVector(0.0, 0.0, 0.0); dependencies = ["n2"])
        )
        register_ref!(
            reg_cyc, RefPoint("n2", SVector(1.0, 0.0, 0.0); dependencies = ["n1"])
        )
        @test_throws ArgumentError resolve_ref_order(reg_cyc)
    end
end
