#' Build ariadne resource graph
#'
#' @name ariadne
#' 
#' @description
#' \code{ariadne} imports the resource graph hosted in the companion package
#' ariadneDB, while also creating a local cache.
#' 
#' @param versions \code{Character list}. A named list of resource versions to
#' load. Latest versions are used if not specified. (Default: \code{NULL})
#' 
#' @param include \code{Character vector}. A vector of resource names to include
#'   in the resulting graph. If \code{NULL}, all resources are included.
#'   (Default: \code{NULL})
#' 
#' @param exclude \code{Character vector}. A vector of resource names to exclude
#'   from the resulting graph. If \code{NULL}, all resources are included.
#'   (Default: \code{NULL})
#' 
#' @param force \code{Logical scalar}. Whether the local cache of the graph
#'   should be overwritten. (Default: \code{FALSE})
#' 
#' @returns An igraph object with the ariadne resource graph.
#' 
#' @seealso
#' \itemize{
#'   \item \code{\link{listResources}}
#'   \item \code{\link{listVersions}}
#'   \item ariadneDB: \url{https://github.com/Minotau-R/ariadneDB}
#'   \item Zenodo: \url{https://zenodo.org/records/18788725}
#' }
#' 
#' @examples
#' # Import default resource graph
#' graph <- ariadne()
#' 
#' # Specify custom resource versions
#' versions <- list(BugSigDB = "v1.2.2", WoL = "v20April2021")
#' graph <- ariadne(versions = versions)
#' 
#' # Import graph for a resource subset
#' graph <- ariadne(include = c("UniProt", "Rhea"))
#' 
#' # Import graph except a resource subset
#' graph <- ariadne(exclude = c("UniProt", "Rhea"))
#' 
#' # Download the graph again and overwrite cache
#' graph <- ariadne(force = TRUE)
NULL


#' @export
#' @rdname ariadne
#' @importFrom igraph graph_from_data_frame graph_attr
#' @importFrom stats setNames
#' @importFrom BiocParallel bpmapply
#' @importFrom data.table rbindlist dcast
ariadne <- function(versions = NULL, include = NULL, exclude = NULL,
    force = FALSE){
    # Check source
    .check_source_validity(names(versions))
    # Check include
    .check_source_validity(include)
    # Check exclude
    .check_source_validity(exclude)
    # Check versions and exclude combinations
    .check_overlap(versions, exclude)
    # Check include and exclude combinations
    .check_overlap(include, exclude)
    # Check force
    if( length(force) != 1L || !is.logical(force) || is.na(force) ){
        stop("'force' must be TRUE or FALSE.", call. = FALSE)
    }
    # Import version metadata
    meta <- versionMetadata
    # Include resources
    if( !is.null(include) ) meta <- meta[meta$source %in% include, ]
    # Exclude resources
    if( !is.null(exclude) ) meta <- meta[!meta$source %in% exclude, ]
    # Set default versions
    default_vers <- meta[meta$default, ]
    default_vers <- setNames(default_vers$version, default_vers$source)
    # If custom versions are not specified
    if( is.null(versions) ){
        # Set to default versions
        versions <- default_vers
    }else{
        # Find unspecified resource versions
        to_add <- setdiff(names(default_vers), names(versions))
        # Add default versions for unspecified resources
        versions <- c(versions, default_vers[to_add])
    }
    # Match requested versions to all available versions
    requested <- paste(names(versions), versions)
    available <- paste(meta$source, meta$version)
    idx <- match(requested, available)
    # Check that versions are valid
    if( anyNA(idx) ){
        stop(
            "Some 'versions' were not found. If it is a very recent release, ",
            "it may not be registered in the database yet.", call. = FALSE
        )
    }
    # Select desired resource versions
    meta <- meta[idx, ]
    # Build urls to download resource graphs
    urls <- paste0(
        "https://zenodo.org/records/", meta$graph, "/files/", meta$source, ".gml"
    )
    # Fetch individual resource graphs
    graph_dfs <- bpmapply(
        .fetch_graph,
        meta$graph, meta$source, meta$key, urls,
        MoreArgs = list(force = force),
        SIMPLIFY = FALSE, USE.NAMES = FALSE
    )
    # Name each graph by corresponding resource
    names(graph_dfs) <- meta$source
    # Build edge data
    edge_df <- graph_dfs |>
        lapply(`[[`, "edges") |>
        rbindlist(idcol = "source", fill = TRUE)
    # Reorder edge columns
    edge_df <- edge_df[ , c("from", "to", "source", "url")]
    # Build node data
    node_df <- graph_dfs |>
        lapply(`[[`, "vertices") |>
        rbindlist(idcol = "source", fill = TRUE)
    # Reduce missing characters to standard NA
    node_df$url[node_df$url == "NA"] <- NA
    # Remove rownames and store node metadata
    node_meta <- unique(node_df[!is.na(node_df$url), c("name", "source", "url")])
    # Widen database-specific names
    node_df <- dcast(node_df, name ~ source, value.var = "specific")
    # Add back node urls
    node_df  <- merge(node_df, node_meta, by = "name", all.x = TRUE)
    # Build final resource graph
    graph <- graph_from_data_frame(edge_df, vertices = node_df)
    # Add versions as attribute to graph
    graph_attr(graph, "versions") <- unlist(versions)
    return(graph)
}


#' @importFrom igraph read_graph as_data_frame
.fetch_graph <- function(gver, res.name, key, url, force){
    # Cache graph from ariadneDB
    cached <- .cache_graph(url, gver, res.name, force)
    # Read graph from cache
    graph <- read_graph(cached, format = "gml")
    # Retrieve nodes and edges tables
    graph_df <- as_data_frame(graph, what = "both")
    # Add version to edge and node urls
    graph_df <- .insert_version(graph_df, key)
    return(graph_df)
}


#' @importFrom httr2 request req_perform
#' @importFrom BiocFileCache bfcquery bfcadd
.cache_graph <- function(url, gver, res.name, force){
    # Initialise cache
    bfc <- .init_cache()
    # Build resource name
    rname <- file.path("ariadneDB", gver, res.name)
    # Check if preprocessed file is cached
    cached <- bfcquery(bfc, rname, field = "rname")$rpath
    # Set cached condition
    is_cached <- length(cached) > 0L
    # Return preprocessed file if available
    if( !force && is_cached ) return(cached[1])
    # Find path for cache subdir
    fpath <- .init_fpath(bfc, rname)
    # Download resource graph
    url |>
        request() |>
        req_perform(fpath)
    # Cache the non-cached GML file
    if( !is_cached ){
        # Add to cache
        bfcadd(
            bfc, rname = rname, fpath = fpath, fname = "exact", action = "asis"
        )
    }
    # Return path to cached preprocessed file
    cached <- bfcquery(bfc, rname)$rpath
    return(cached)
}


#' @importFrom stringi stri_replace_first_fixed
.insert_version <- function(graph_df, key){
    # For both edges and nodes data
    graph_df <- lapply(graph_df, function(x){
        # Replace version placeholders with actual versions
        if( !is.null(x$url) ){
            x$url <- stri_replace_first_fixed(x$url, "{version}", key)
        }
        return(x)
    })
    return(graph_df)
}


.generic2specific <- function(edges, nodes, what = c("from", "to")){
    # Match generic names to specific names used by resources
    idx <- match(edges[[what]], nodes$name)
    idy <- match(edges$source, names(nodes))
    # Retrieve specific names by indexing
    specific <- nodes[cbind(idx, idy)]
    return(specific)
}


.check_source_validity <- function(x){
    # Check that all x are valid resources
    if( !all(x %in% resourceCatalogue$resource) ){
        # Get argument name
        x_name <- deparse(substitute(x))
        # Raise error
        stop("Some resources in '", x_name, "' were not found.", call. = FALSE)
    }
}


.check_overlap <- function(x, y){
    # Check that x and y do not overlap
    if( length(intersect(x, y)) != 0L ){
        # Get argument names
        x_name <- deparse(substitute(x))
        y_name <- deparse(substitute(y))
        # Raise error
        stop("'", x_name, "' and '", y_name, "' cannot overlap.", call. = FALSE)
    }
}
