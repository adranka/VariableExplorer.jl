# Statistics and quick plots of one column of a vector, matrix or table.
#
# Julia computes everything over all rows that pass the tab's filters, and sends the window
# only what it draws: some numbers, histogram bins or counts, and a few hundred points.

"Longer columns are summarized from this many evenly spaced rows."
const MAX_SUMMARY_ROWS = 10_000_000
const MAX_LINE_POINTS = 600
const MAX_TOP_VALUES = 10
const MAX_SUMMARY_LEVELS = 50

"""
    column_summary(col, rows = nothing) -> Dict

Statistics of the column `col`, and the data for its plots. `rows` are the rows to include,
in order, counted from 1; by default all.
"""
function column_summary(col::AbstractVector, rows = nothing)
    col = hostcopy(unitless(col))
    rows = something(rows, 1:length(col))
    d = Dict{String,Any}("rows" => length(rows))
    levels = _choices(col)
    if levels !== nothing
        d["levels"] = String[_truncate(_celltext(v), 100) for v in first(levels, MAX_SUMMARY_LEVELS)]
        d["nlevels"] = length(levels)
    end
    sample = nothing
    if length(rows) > MAX_SUMMARY_ROWS
        sample = round.(Int, range(1, length(rows); length = MAX_SUMMARY_ROWS))
        rows = view(rows, sample)
        d["sampled"] = MAX_SUMMARY_ROWS
    end
    # `map` gives the values the narrowest type, also those of a `Vector{Any}`.
    values = map(i -> _blank_to_missing(_getrow(col, i)), rows)
    present = collect(skipmissing(values))
    isconcretetype(eltype(present)) || (present = map(identity, present))
    d["missing"] = length(values) - length(present)
    T = eltype(present)
    if isempty(present)
        d["kind"] = "empty"
    elseif T <: Real && T !== Bool && _summarize_numbers!(d, values, present)
        d["kind"] = "number"
        # Positions in the whole column, not in the sample.
        if sample !== nothing
            foreach(p -> p[1] = sample[p[1]], d["line"])
            d["linegroup"] = round(Int, d["linegroup"] * d["rows"] / length(sample))
        end
    elseif all(v -> v isa Union{Date,DateTime}, present)
        d["kind"] = "time"
        _summarize_times!(d, T === Date || T === DateTime ? present : DateTime.(present))
    else
        d["kind"] = "category"
        _summarize_categories!(d, present)
    end
    return d
end

# `false` if the numbers are of a type that has no `Float64` value.
function _summarize_numbers!(d, values, present)
    floats = try
        Float64[Float64(v) for v in present]
    catch
        return false
    end
    finite = isfinite.(floats)
    d["nonfinite"] = count(!, finite)
    d["line"], d["linegroup"] = _line_points(values)
    all(finite) || (present = present[finite]; floats = floats[finite])
    isempty(present) && return true
    # The values themselves, not as Float64, so that big integers stay exact.
    sort!(present)
    sort!(floats)
    d["min"], d["max"] = cellvalue(first(present)), cellvalue(last(present))
    d["distinct"] = _count_distinct(present)
    d["mean"] = cellvalue(mean(floats))
    length(floats) > 1 && (d["std"] = cellvalue(std(floats)))
    d["q1"], d["median"], d["q3"] = cellvalue.(quantile(floats, (0.25, 0.5, 0.75); sorted = true))
    d["histogram"] = _histogram(floats, eltype(present) <: Integer; type = _bintype(eltype(present)))
    return true
end

_count_distinct(sorted) = 1 + count(i -> !isequal(sorted[i], sorted[i-1]), 2:length(sorted))

_histogram_bins(n) = clamp(ceil(Int, 2 * cbrt(n)), 5, 24)

"""
Counts of `sorted` in bins with round edges, or `nothing` if the range is too wide. Bins of
whole numbers also have their last value: 0 to 4 and 5 to 9, not 0 to 5 and 5 to 10. There are about `bins`.
`type` is the type the values had (see `_bintype`).
"""
function _histogram(sorted::Vector{Float64}, integers::Bool, bins::Int = _histogram_bins(length(sorted)); type::Type = Float64)
    lo, hi = first(sorted), last(sorted)
    isfinite(hi - lo) || return nothing
    nice = _nice_step((hi - lo) / bins)
    step = integers ? max(nice, 1.0) : nice
    # One bin if all values are equal, or too close for steps between them.
    (hi == lo || lo + step == lo || hi - step == hi) &&
        return Dict{String,Any}("edges" => [lo, hi], "counts" => [length(sorted)])
    first_edge = _bin_number(type(lo), step)
    nbins = Int(_bin_number(type(hi), step) - first_edge) + 1
    edges = [_bin_edge(first_edge + k, step) for k in 0:nbins]
    h = Dict{String,Any}("edges" => edges, "counts" => _bin_counts(sorted, Float64.(type.(edges))))
    integers && (h["last"] = edges[2:end] .- 1)
    return h
end

# A decimal such as 0.3 is stored as the closest number of its type, and so is the edge of a bin. Both must round to the
# same one, or 0.3 would be in the bin below the one that starts there: `0.3 / 0.1` and `3 * 0.1` aren't exact.

"The type to compare a value of type `T` with the edges of bins in."
_bintype(::Type{T}) where {T} = T === Float16 || T === Float32 ? T : Float64

"The lower edge of bin `k`, where bin 0 starts at 0, without the digits that only rounding brought."
function _bin_edge(k::Float64, step::Float64)
    e = k * step
    # With that many bins, those digits can matter.
    return isinteger(step) || abs(k) > 1e11 || !isfinite(e) ? e : round(e; sigdigits = 15) + 0.0
end

"The number of the bin that `v` is in."
function _bin_number(v::Real, step::Float64)
    T = _bintype(typeof(v))
    x = T(v)
    q = Float64(x) / step
    k = round(q)
    # Only close to an edge does rounding matter.
    (!isfinite(q) || abs(q - k) > 0.001 + eps(T) * abs(q)) && return floor(q)
    return x >= T(_bin_edge(k, step)) ? k : k - 1
end

"The smallest of 1, 2 or 5 times a power of 10 that is at least `x`."
function _nice_step(x::Float64)
    x > 0 || return 1.0
    p = exp10(floor(log10(x)))
    p > 0 || return x
    return p * (x <= p ? 1.0 : x <= 2p ? 2.0 : x <= 5p ? 5.0 : 10.0)
end

"How many values of `sorted` are in each bin, which includes its lower edge."
function _bin_counts(sorted, edges)
    starts = [searchsortedfirst(sorted, e) for e in edges]
    starts[1], starts[end] = 1, length(sorted) + 1
    return diff(starts)
end

# Bins are a whole number of days or milliseconds.
_summarize_times!(d, present::Vector{Date}) = _summarize_times!(d, present, Dates.Day(1))
_summarize_times!(d, present::Vector{DateTime}) = _summarize_times!(d, present, Dates.Millisecond(1))

function _summarize_times!(d, present::Vector, unit::Dates.Period)
    sort!(present)
    lo, hi = first(present), last(present)
    d["min"], d["max"] = string(lo), string(hi)
    d["median"] = string(present[(end+1)÷2])
    d["distinct"] = _count_distinct(present)
    width = max(1, cld(Dates.value(hi - lo) + 1, _histogram_bins(length(present))))
    edges = collect(lo:width*unit:hi)
    push!(edges, last(edges) + width * unit)
    d["histogram"] = Dict{String,Any}("edges" => string.(edges), "counts" => _bin_counts(present, edges))
    unit isa Dates.Day && (d["histogram"]["last"] = string.(edges[2:end] .- unit))
    return
end

function _summarize_categories!(d, present)
    counts = Dict{eltype(present),Int}()
    for v in present
        counts[v] = get(counts, v, 0) + 1
    end
    d["distinct"] = length(counts)
    # If every value is different there is nothing to rank.
    length(counts) == length(present) > 1 && return
    ranked = [(n, _truncate(_celltext(v), 100)) for (v, n) in counts]
    k = min(MAX_TOP_VALUES, length(ranked))
    top = partialsort!(ranked, 1:k; by = ((n, text),) -> (-n, text))
    d["top"] = [Dict{String,Any}("value" => text, "count" => n) for (n, text) in top]
    return
end

"""
Points `[position, value]` that draw `values` in order, and how many rows each group holds.
A long column is cut into groups, of which the smallest and largest value are kept, so
that no spike is lost. Values that can't be drawn are `nothing`, which breaks the line.
"""
function _line_points(values)
    n = length(values)
    points = Vector{Any}[]
    if n <= MAX_LINE_POINTS
        for (i, v) in enumerate(values)
            y = _drawable(v)
            push!(points, Any[i, y])
        end
        return points, 1
    end
    group = cld(n, MAX_LINE_POINTS ÷ 2)
    for from in 1:group:n
        low = high = 0
        ylow, yhigh = Inf, -Inf
        for i in from:min(from + group - 1, n)
            y = _drawable(values[i])
            y === nothing && continue
            y < ylow && ((low, ylow) = (i, y))
            y > yhigh && ((high, yhigh) = (i, y))
        end
        if low == 0
            push!(points, Any[from, nothing])
        else
            for i in minmax(low, high)
                push!(points, Any[i, i == low ? ylow : yhigh])
                low == high && break
            end
        end
    end
    return points, group
end

function _drawable(v)
    ismissing(v) && return nothing
    y = Float64(v)
    return isfinite(y) ? y : nothing
end
