#' Link ids to names and vice versa
#' 
#' @name linkNames
#' 
#' @description
#' \code{linkNames} retrieves the corresponding names for a set of ids and
#' vice versa. It can be used to link feature names to ids that can be directly
#' passed to `weavePath` and `weaveComplex`.
#' 
#' @param graph An igraph object.
#' 
#' @param x \code{Character scalar}. A feature type present as a node in
#'   \code{graph}.
#' 
#' @param ids \code{Character vector}. A set of ids to link to their
#'   corresponding names. (Default: \code{NULL})
#' 
#' @param names \code{Character vector}. A set of names to link to their
#'   corresponding ids. (Default: \code{NULL})
#' 
#' @param force \code{Logical scalar}. Whether the fetched resources should
#'   overwrite any previously cached files. (Default: \code{FALSE})
#' 
#' @param verbose \code{Logical scalar}. Should messages be printed in the
#'   console. (Default: \code{TRUE})
#' 
#' @param ... Unused.
#' 
#' @returns
#' A \code{\link[multifactor:linkmap]{linkmap}} with ids and names in the first
#' and second column, respectively.
#' 
#' @examples
#' # Retrieve resource graph
#' graph <- ariadne()
#' 
#' # Fetch names for all Gut Metabolic modules
#' linkNames(graph, "gmm")
#' 
#' # Fetch names for a set of KO ids
#' linkNames(graph, "ko", ids = c("K00001", "K00844", "K03455"))
#' 
#' # Fetch names for a set of EC names
#' linkNames(graph, "ec", names = c("alcohol dehydrogenase", "alditol oxidase"))
NULL


#' @export
#' @rdname linkNames
#' @importFrom igraph as_data_frame graph_attr
#' @importFrom multifactor linkmap
setMethod("linkNames", signature = c(graph = "igraph"),
    function(graph, x, ids = NULL, names = NULL, force = FALSE, verbose = TRUE){
    # Retrieve nodes data
    node_df <- as_data_frame(graph, what = "vertices")
    # Check that node exists
    if( !x %in% node_df$name ){
        stop("'x' must be in 'graph'.", call. = FALSE)
    }
    # Check input keys
    if( !is.null(ids) && !is.null(names) ){
        stop("Either 'ids' or 'names' can be specified.", call. = FALSE)
    }
    # Retrieve corresponding node from graph
    g <- node_df[node_df$name == x, , drop = FALSE]
    # Get specific name of x for source database
    g$spec <- .generic2specific(g, node_df, "name")
    # Specify file-based resource version
    if( !is.na(g$url) ) g$version <- graph_attr(graph, "versions")[[g$source]]
    # Map ids and names to one another
    name_links <- .fetch_node(g, ids, names, force)
    # Return empty object if no names are available
    if( is.null(name_links) ) return(NULL)
    # Select ids and names that matched an entry
    name_links <- name_links |>
        .match_key2val(x, 1L, ids, verbose) |>
        .match_key2val(x, 2L, names, verbose)
    # Use keywords as column names
    colnames(name_links) <- c(x, paste0(x, ".name"))
    # Convert characters to factors
    name_links[] <- lapply(name_links, as.factor)
    return(name_links)
})

#' @importFrom stringi stri_replace_first_fixed stri_replace_first_regex
#'   stri_replace_all_regex stri_detect_fixed
#' @importFrom KEGGREST listDatabases keggList
#' @importFrom arrow read_parquet open_dataset
#' @importFrom data.table fread as.data.table
#' @importFrom dplyr select filter collect
#' @importFrom tidyselect all_of
#' @importFrom enviPathR epList
#' @importFrom readr read_lines
#' @importFrom rlang sym
.fetch_node <- function(g, ids, names, force){
    # Check if values exist
    is_init <- !is.null(ids)
    is_exit <- !is.null(names)
    # Select initial values
    init <- if( is_init ) unique(ids) else if( is_exit ) unique(names) else NULL
    # Check nodes where init is necessary
    if( g$name == "kegg_genes" && !is_init ){
        stop("Only searches with 'ids' are currently supported for ", g$name,
            ".", call. = FALSE)
    }
    
    if( !is.na(g$url) ){
        # Build name colname
        name_col <-  paste0(g$spec, "_name")
        # If feature is msig
        if( g$name == "msig" ){
            # Remove id suffix
            name_col <- stri_replace_first_fixed(name_col, "_id", "")
        }
        # Get file path to cached resource
        cached <- .cache_resource(
            g$name, "name", g$spec, name_col, g$source, g$version, g$url, force
        )
        # If initial values are given
        if( is_init ){
            # Filter linkmap before importing
            name_links <- cached |>
                open_dataset() |>
                dplyr::select(all_of(c(g$spec, name_col))) |>
                filter(!!sym(g$spec) %in% ids) |>
                collect() |>
                as.data.frame()
        }else{
            # Read linkmap from parquet
            name_links <- read_parquet(
                cached, col_select = all_of(c(g$spec, name_col))
            )
        }
    }else if( g$KEGG %in% c(listDatabases(), "ec", "network") ){
        # Use ids as input if specified and not too many
        if( !is_init || length(init) > 50 ) init <- g$KEGG
        # Get linkmap of feature names
        name_links <- init |>
            keggList() |>
            as.data.table(keep.rownames = TRUE)
        # Keep only first name for non-ko features
        name_links[g$KEGG != "ko", V2 :=  stri_replace_first_regex(V2, ";.*", "")]
    }else if( stri_detect_fixed(g$name, "envipath") ){
        # List available objects
        name_links <- epList(g$enviPath)
        # Select columns of interest
        name_links <- name_links[c("id", "name")]
    }else if( g$name == "ott" ){
        # Link ott ids and names
        name_links <- .queryOTT(g$name, "name", init, 1e6, flip = is_exit)
    }else if( g$name %in% c("chebi", "taxid") ){
        # Select endpoint based on node
        endpoint <- switch(g$name, chebi = "Rhea", taxid = "UniProt")
        # Add iri to ids
        if( is_init ) init <- .add_iri(init, endpoint, g$name)
        # Fetch names with SPARQL query
        name_links <- .querySPARQL(
            g$name, "name", g$name, "name", endpoint, init, 1e6, flip = is_exit
        )
        # Strip iri from ids
        name_links[[1L]] <- .strip_iri(name_links[[1L]], g$name)
    }else{
        return(NULL)
    }
    # Add placeholders to column names
    colnames(name_links) <- c("ids", "names")
    return(name_links)
}


.match_key2val <- function(linkmap, x, what, init, verbose){
    # Return original linkmap if no keyword is defined
    if( is.null(init) ){
        return(linkmap)
    }
    # Retrieve keywords ("ids" and "names")
    keys <- colnames(linkmap)
    # Define function to order keywords
    order_fun <- switch(what, identity, rev)
    # Order keywords
    keys <- order_fun(keys)
    # Find matched and total unmatched keys
    idx <- match(init, linkmap[[what]])
    total_unmatched <- sum(is.na(idx))
    # If there are unmatched keys
    if( verbose && total_unmatched != 0L ){
        # Warn about unmatched keys
        warning(keys[2L], " for ", total_unmatched, " ",  x, " ", keys[1L],
            " not found.", call. = FALSE)
    }
    # Create id2name linkmap
    linkmap <- data.frame(
        x = init, y = linkmap[idx, ][[keys[2L]]], row.names = NULL
    )
    # Reorder columns based on input keyword
    linkmap <- order_fun(linkmap)
    return(linkmap)
}


# Define function to add names to linkmap from weave
.add_names <- function(graph, x, verbose){
    # Fetch origin names
    origin <- colnames(x)[1L]
    # If origin in graph nodes
    if( origin %in% V(graph)$name ){
        x[[paste0(origin, ".name")]] <- linkNames(
           graph, origin, x[[1L]], verbose = verbose
        )[[2L]]
    }
    # Fetch target names
    target <- colnames(x)[2L]
    x[[paste0(target, ".name")]] <- linkNames(
        graph, target, x[[2L]], verbose = verbose
    )[[2L]]
    return(x)
}
